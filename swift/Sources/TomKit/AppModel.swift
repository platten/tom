import Foundation
import Observation

/// The app's one lifetime object: the database, the command router, the feed
/// schedule and the report stack, hanging off one main-actor object that
/// lives exactly as long as the application does.
///
/// The rules these parts follow were spelled out at the launch itself long
/// ago: build the service, build the refresher on the stored policy *rather
/// than corrected afterwards*, hold the scope that is never disposed, hand
/// everything to the view tree, and start the schedule only after the app is
/// on screen — "so a test that pushes a screen must never find itself
/// fetching over the network." Each of those carried a comment explaining
/// why the thing belonged to the application and not to any screen; here the
/// answers are the same and the *type* is where they live: being held for
/// the whole run is what this object is.
///
/// `@unchecked Sendable` records the discipline its parts already document:
/// main-actor isolation serializes every access, and the mark is what lets
/// the application entry point hold one on any thread it is handed.
@Observable
@MainActor
public final class AppModel: @unchecked Sendable {
    public let bridge: Bridge
    public let service: TomService
    public let router: CommandRouter
    public let refresher: FeedRefresher
    public let notifier: OneOnOneNotifier
    public let reports: ReportQueue

    /// The recap email's polisher, injected at construction: the sheet
    /// polishes through this one seam, so every test hands it a mock and
    /// the real model is only ever reached behind the protocol.
    /// Construction arms nothing — `SystemNotesPolisher` is inert until
    /// `polish` is called, and a hand-over mock is exactly the mock.
    public let notesPolisher: any MeetingNotesPolisher

    /// The login clock, injected at construction: the status menu's toggle
    /// reads and flips through this one seam, so every test hands it a fake
    /// and the real model is only ever reached behind the protocol.
    public let launchAtLogin: any LaunchAtLogin

    /// The Obsidian export's seam, injected at construction: the record and
    /// edit saves sync through this one door, so every test hands it a fake
    /// and the real engine — the folder choice and the bookmark included — is
    /// only ever reached behind the protocol. Construction arms nothing: with
    /// no folder chosen the engine answers silence, and a failed sync is a
    /// published problem, never a failed save.
    public let obsidianSync: any ObsidianSyncing

    /// The section on screen, or nil for nothing in particular — the rail
    /// needs a value to light up, and nil is the honest answer for the first
    /// beat and for any future window that shows no section at all.
    ///
    /// The didSet keeps the debug walk's window scope in step with the main
    /// window: any selection writes mean the main window's surface owns the
    /// walk (including when the Settings window is still open — the harness
    /// switches back by this leaf, not by closing the other window).
    public var selection: TomSection? {
        didSet {
            #if DEBUG
            // Any selection write is the main window's surface — including
            // when the Settings window is still open (the harness switches
            // back through this leaf, not by closing the other window).
            setTestFocusScope(.main)
            #endif
        }
    }

    /// Which person the People section has selected, nil meaning nobody —
    /// the detail pane's empty state. The one source of truth for that
    /// selection: the people list binds it directly, `showPerson` sets it
    /// from elsewhere (a due row, a search hit), and the *section* rides in
    /// `selection` beside it.
    public var selectedPersonId: Int64?

    /// Whether the person form sheet is showing. The shell hosts one sheet
    /// and the ⌘N command opens it — the native equivalent of the form
    /// route this replaces, so the command and any future on-screen add
    /// button set this instead of each holding their own presentation.
    public var personFormPresented = false

    /// Whether the export sheet is showing. The two export doors — the
    /// toolbar button and the menu leaf — set this instead of each opening
    /// the save panel themselves; the sheet's Export button runs the bytes →
    /// panel → write flow, and Cancel dismisses without attempting anything.
    public var exportSheetPresented = false

    /// Which person the form is editing, nil meaning "a new person". The
    /// whole difference between the form's two lives — the home screen's
    /// add button made an add and the people screen's edit button made an
    /// update, and one form has always decided from exactly this bit of
    /// information.
    public var personFormPersonId: Int64?

    /// What the restore/undo confirmation sheet should say, nil whenever it
    /// is closed. The person form gets a Bool because its content is derived
    /// state the form computes itself; a restore prompt cannot — the preview,
    /// the live counts, the checked file's own text and which flow asked *are*
    /// the content, so payload and presentation are one optional value
    /// (`.sheet(item:)`), and a prompt that exists before its dialog cannot
    /// exist at all. A "source path" is carried as the *text* instead,
    /// because the two-call rule is that the file written is the file that
    /// was checked — the checked text is held across the dialog; a path
    /// could point at different bytes by confirm time.
    public var restorePrompt: RestorePrompt?

    /// The query the search screen holds. On the model rather than in the
    /// view because the screen this replaces stayed mounted under a pushed
    /// person route — backing out returned to the SAME query and results —
    /// and a native section switch unmounts the screen, so the state has to
    /// outlive it for the re-entry to show the user the same thing.
    public var searchQuery = ""

    /// The last fetch's hits, nil meaning "show nothing": either no search
    /// has run (the screen shows its empty prompt) or the last edit went
    /// blank. Non-nil with all three groups empty is the "no matches" case
    /// — so nil-vs-not is the difference between the prompt and that line,
    /// exactly the null-versus-list test this screen has always made.
    public private(set) var searchResults: SearchResults?

    /// Runs the query against the core, with the long-standing semantics:
    /// trim first, and blank shows nothing; a throw shows nothing and
    /// publishes nothing, because a search that cannot reach the database is
    /// not an event worth a banner. The limit is 30, unchanged.
    public func runSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = nil
            return
        }
        searchResults = try? service.search(query: query, limit: 30)
    }

    /// Bumped when the ⌘F command should take the caret back to the open
    /// search screen's own field instead of re-opening anything — behavior
    /// that "reads as one command with one effect however
    /// many times it is pressed". The tick stands where a stored closure
    /// cannot: a handler kept here would hold a *copy* of the view and write
    /// focus into the copy (the stored-copy trap), while the view's
    /// own `onChange` of this number writes on the live instance. Production
    /// behavior, not debug: the caret is what the user asked for, and so is
    /// the search screen's own `.search` claim that bumps this.
    public private(set) var searchFocusTick = 0

    /// Requests the caret. Harmless with no search screen open to hear it:
    /// everywhere else the base claim answers ⌘F by selecting the section,
    /// and this simply ticks while nobody observes.
    public func requestSearchFocus() {
        searchFocusTick += 1
    }

    /// The feeds twin of `requestSearchFocus`: ⌘⇧F on the open feeds tab
    /// takes the caret to its label field instead of re-opening the window
    /// already up, and the tick stands where a stored closure cannot
    /// (the stored-copy trap) — the view's own `onChange` writes on the live
    /// instance. Production behavior for the same reason.
    public private(set) var feedsFocusTick = 0

    /// Requests the feeds caret. Harmless unheard, for `requestSearchFocus`'s
    /// reason: everywhere else the base claim answers ⌘⇧F by opening the
    /// Settings window at the Feeds tab, and this simply ticks while nobody
    /// observes.
    public func requestFeedsFocus() {
        feedsFocusTick += 1
    }

    /// Which tab the Settings window shows — the app's one preference
    /// (General) or the feeds screen (Feeds). Read by the Settings scene's
    /// content on every render, so a tab picked here shows on the window's
    /// first frame. Kept in the model (not in the window's own state) for the
    /// same reason `searchQuery` lives there: a window that closes and opens
    /// must show the user the tab they were on.
    public var settingsTab: SettingsTab = .general

    /// Bumped once per requested settings-window opening. The tick stands
    /// where a stored closure cannot — the shell's own `onChange` of this
    /// number calls `openSettings`, which is the only door that opens the
    /// window from in-process code — and it is bumped only by
    /// `openFeedsSettings`, never by the feeds tab itself (that door opens
    /// the add sheet, not the window).
    public private(set) var settingsOpenTick = 0

    /// The feeds doors' one move — the View menu's "Calendar Feeds…" and the
    /// feed-problem card: select the Feeds tab and ask for the window. The
    /// tab is set first, so the window opens *at* the Feeds tab, not at a
    /// default that then jumps.
    public func openFeedsSettings() {
        settingsTab = .feeds
        #if DEBUG
        setTestFocusScope(.settings)
        #endif
        settingsOpenTick += 1
    }

    /// The one-shot request behind "Schedule new 1:1": the day the calendar
    /// should present its add-event sheet for. A trigger, not state — the
    /// view consumes it (see `consumeAddEventRequest`), so a request raised
    /// while the calendar is up presents at once and one raised from another
    /// section presents when the calendar appears.
    public private(set) var addEventRequest: Date?

    /// The schedule door's one move — the status menu's and the File menu's
    /// "Schedule new 1:1": select Calendar first, then raise the request, so
    /// the sheet opens *on* the calendar, not at a section that then jumps.
    ///
    /// The navigation is deferred while a detail sheet is up: selecting
    /// Calendar unmounts the current detail view, and the sheets it owns
    /// (the record sheet, the meeting and item editors) carry `@State`
    /// drafts that unmounting would discard. The request stands through the
    /// deferral; the navigation lands when the last detail sheet closes (see
    /// `setDetailSheetPresented`), and the calendar then presents the sheet
    /// exactly once.
    public func scheduleNew1on1() {
        addEventRequest = Date()
        if detailSheetPresented {
            pendingScheduleNavigation = true
        } else {
            selection = .calendar
        }
    }

    /// Whether the detail pane currently has a sheet of its own up. Reported
    /// by the views that own discardable sheets (`PersonDetailView`,
    /// `ItemsView`) around their `.sheet` presentations; the shell's own
    /// person form and restore prompt live on `TomRootView` and survive a
    /// section change, so they are not counted here.
    private var detailSheetPresented = false

    /// A schedule raised while `detailSheetPresented` was true, waiting for
    /// the last detail sheet to close.
    private var pendingScheduleNavigation = false

    /// A detail pane reports its sheets opening and closing. When the last
    /// one closes and a schedule was deferred by it, the deferred navigation
    /// lands here — the one place the wait ends.
    public func setDetailSheetPresented(_ presented: Bool) {
        detailSheetPresented = presented
        if !presented && pendingScheduleNavigation {
            pendingScheduleNavigation = false
            selection = .calendar
        }
    }

    /// Takes the request if one stands. The view's door: called from
    /// `CalendarView`'s appear and change handlers, and only there.
    public func consumeAddEventRequest() -> Date? {
        let raised = addEventRequest
        addEventRequest = nil
        return raised
    }

    /// Bumped whenever rows the screens show have changed through the model.
    /// The queue and the people list used to refresh in one read, because
    /// they shared a screen; the split views cannot, so
    /// they watch this counter instead — archiving someone due removes them
    /// from the queue, and only a shared signal makes both views agree.
    public private(set) var dataRevision = 0

    /// Says "the rows changed" from outside this class — the restore flow's
    /// report is made in `TomRootView`'s statics, which cannot write the
    /// counter directly (`private(set)` is this class's line of defense) but
    /// must still make every screen re-read after a database-wide swap.
    public func noteDataChanged() {
        dataRevision += 1
    }

    public init(
        bridge: Bridge,
        service: TomService,
        scheduler: any FeedScheduling = SystemFeedScheduler(),
        fetcher: any FeedFetching = FeedFetcher(),
        now: @escaping @Sendable () -> Date = Date.init,
        notifierArming: any NotificationArming = SystemNotificationArming(),
        notesPolisher: any MeetingNotesPolisher = SystemNotesPolisher(),
        launchAtLogin: any LaunchAtLogin = SystemLaunchAtLogin(),
        obsidianSync: (any ObsidianSyncing)? = nil
    ) {
        self.bridge = bridge
        self.service = service
        self.router = CommandRouter()
        self.reports = ReportQueue()
        self.notesPolisher = notesPolisher
        self.launchAtLogin = launchAtLogin
        // The Obsidian engine is built on the service the same way the
        // notifier is built on the scheduler: the seam takes a fake in tests,
        // and the real engine rides the live database — no folder chosen, so
        // it answers silence until the Settings tab says otherwise.
        self.obsidianSync = obsidianSync ?? ObsidianSync(service: service)
        // The notifier rides the same scheduler and clock as the refresher:
        // one seam the tests can freeze, and construction arms nothing —
        // like the refresher, the first pass happens in `start()`.
        self.notifier = OneOnOneNotifier(
            service: service,
            arming: notifierArming,
            scheduler: scheduler,
            now: now
        )
        // The policy is seeded from the store at construction rather than
        // left at the refresher's default hour: a refused interval change
        // must leave the live policy answering the number the store keeps
        // (the refused-interval test pins it), and construction arms nothing
        // — timers happen only in `start()`, or in `setPolicy` once started
        // — so this read cannot start a pass at a time nobody chose, the
        // very worry the launch ordering was written against. The `?? nil`
        // flattening is `startSchedule`'s rule: unreadable is "never".
        let storedMinutes = (try? service.feedRefreshMinutes()) ?? nil
        self.refresher = FeedRefresher(
            service: service,
            fetcher: fetcher,
            policy: FeedRefreshPolicy(storedMinutes: storedMinutes),
            scheduler: scheduler,
            now: now
        )
        refreshUndoAvailability()
    }

    /// Turns the feed schedule on. Deliberately not part of `init`: the
    /// long-standing rule is that starting is called only from the
    /// application entry point, never from a view — and that rule is what
    /// kept its tests off the network.
    /// The same rule keeps this refresher inert in every view test here —
    /// constructing a screen must never fetch, and *starting* stays a call
    /// the application entry point makes once.
    ///
    /// The policy is set before the start, for the reason the launch has
    /// always read the stored interval before anything else: "constructing
    /// one at the default hour and then telling it
    /// otherwise would start a startup pass at a time nobody chose." Here the
    /// same guarantee takes two lines instead of a reordered constructor,
    /// because `setPolicy` before `start` only stores — nothing is armed
    /// until `start` runs, so no pass is ever scheduled at the default hour.
    ///
    /// Returns without starting anything when a *launched* app has a scratch
    /// database but no loopback feed origin: a UI test that moved the rows
    /// has not said where calendars come from, and the schedule is the one
    /// thing that fires with nobody pressing anything — it would have only
    /// the real internet to ask. Tests that do drive feeds set
    /// `TOM_TEST_FEED_BASE` and get their schedule against the loopback,
    /// which is what the loopback exists for.
    public func startSchedule() {
        #if DEBUG
        if TestHooks.enabled && TestHooks.feedBase == nil { return }
        #endif
        // `try?` of an optional-returning call doubles the optional; `?? nil`
        // flattens it, because a setting that cannot be read means "never"
        // no more than a stored row saying never does.
        let minutes = (try? service.feedRefreshMinutes()) ?? nil
        refresher.setPolicy(FeedRefreshPolicy(storedMinutes: minutes))
        refresher.start()
        #if DEBUG
        // A test launch must never arm the system: the authorization prompt
        // would sit over the UI under test, and the tick would race the
        // harness's own clock. (The no-feed-base case above already returned.)
        if TestHooks.enabled { return }
        #endif
        notifier.start()
    }

    /// Reports one sentence to the user, stacked under anything still up.
    public func publish(_ text: String) {
        reports.publish(Report(text: text))
    }

    /// Reports a FAILURE to the user — drawn tinted by the banner view. The
    /// classification is the long-standing one: failure joins and the catches
    /// that carry a whole screen are problems; guards, refusals
    /// inside a happy flow, and success lines stay ordinary `publish`.
    public func publishProblem(_ text: String) {
        reports.publish(Report(text: text, problem: true))
    }

    /// Bumped once per requested hop; screens observe it and check
    /// ownership before moving their walk. The counter itself rides every
    /// build so the views' `onChange` of it compiles in release — but only
    /// the debug router below ever bumps it, so in release the observation
    /// never fires and behaviour is untouched.
    ///
    /// The walk it drives is *logical*, not AppKit focus: on this SDK no
    /// focus write in a split detail sticks after a programmatic navigation
    /// while the rail holds first responder (the spike rulings), so each
    /// screen keeps its walk position in its own `@State`
    /// and reports it in AX-visible text instead of pretending to hold
    /// keyboard focus.
    public private(set) var testFocusTick = 0

    /// Bumped once per requested *activation* of the walk's current stop —
    /// the fire half of the protocol the hop counter walks. Same lifetime
    /// and same inert-in-release story as `testFocusTick`: Return cannot
    /// reach a split detail's stops here (the rulings again), so the debug
    /// menu fires what the walk points at, through the screen's own action
    /// code.
    public private(set) var testActivateTick = 0

    #if DEBUG
    // The debug focus router. On this machine Tab keystrokes never reach a
    // split-detail's SwiftUI focus stops and no click lands on window
    // content (`TomAppSession`'s rulings, confirmed by the hierarchy dump),
    // so a UI test cannot walk a screen's controls the way
    // a user does — and the spikes' final finding is worse: after a
    // programmatic split navigation *no* focus write lands in a detail at
    // all while the rail holds first responder (`@FocusState` writes and
    // `.defaultFocus` both read back nil, the spike rulings again). So
    // the walk is logical, not real: a screen with focusable stops claims a
    // token while it is visible, the debug-only "Focus Next" menu bumps
    // `testFocusTick`, and the topmost claimer — the one whose
    // `isTestFocusOwner` answers true — moves its own walk pointer (a plain
    // `@State`, reported in AX-visible text so tests can read where the
    // walk stands), while "Activate Focused" bumps `testActivateTick` and
    // the same owner runs that stop's real action — the code its button
    // and its Return handler run. The screen's genuine `@FocusState` stays
    // declared and stays wired to Return, because for a real user with full
    // keyboard access Tab does reach every stop and Return does fire it;
    // the router simply cannot ride that channel from this runner. It is a
    // stack of tokens and two counters on purpose: no closures are stored,
    // because an escaped closure would capture a *copy* of a value-type
    // view and move its pointer in a stale copy, while the screens' own
    // `onChange` runs on the live instance. A sheet claims after its
    // presenter and releases on dismiss, so the walk descends into a sheet
    // and hands back when it closes. The claims are scoped to the window the
    // view lives in — the main window's screens claim for the main window,
    // the Settings window's claim for the Settings window — and only the
    // scoped topmost claim answers: a walk in one window must never shadow
    // the walk in the other, which is the case the whole flow is testing.
    /// The window a walk belongs to — the one the harness is driving.
    /// Shared with the views, so it is public.
    public enum TestFocusScope: Equatable {
        case main
        case settings
    }

    // The window whose walk the router currently follows. Navigation and the
    // Settings window's appearance set it — every surface the test switches
    // to — and claiming sets it as well, so the first claim of a surface
    // always agrees with the leaf that brought the test to it.
    private var testFocusScope: TestFocusScope = .main

    private var testFocusTokens: [(token: UUID, scope: TestFocusScope)] = []

    /// Records that a visible screen owns the focus walk until it releases
    /// or something claims on top of it. Claiming also moves the router's
    /// attention to the window the claim belongs to — the scope rides along
    /// so that a claim made by a young screen (a just-opened Settings
    /// window) cannot be shadowed by stale claims from another window.
    public func claimTestFocus(_ scope: TestFocusScope) -> UUID {
        let token = UUID()
        testFocusTokens.append((token, scope))
        testFocusScope = scope
        return token
    }

    /// Ends a claim; releasing the top hands the walk to the screen under it.
    public func releaseTestFocus(_ token: UUID) {
        testFocusTokens.removeAll { $0.token == token }
    }

    /// Whether `token` is the topmost claim in the current window — true
    /// only for the view that should answer the next hop. Claims outside
    /// the current window (a screen under a sheet, a sibling screen in the
    /// sidebar, the other window's tabs) are ignored, never honored.
    public func isTestFocusOwner(_ token: UUID) -> Bool {
        let candidates = testFocusTokens.filter { $0.scope == testFocusScope }
        return candidates.last?.token == token
    }

    /// The surface the router follows — a plain setter left to the
    /// navigation leaves and the views that own a surface (the settings
    /// window's appearance and dismissal), because the two otherwise drift
    /// apart and the walk silently answers for the wrong window.
    public func setTestFocusScope(_ scope: TestFocusScope) {
        testFocusScope = scope
    }

    /// Requests one hop. Harmless with no claimant: a screen without
    /// focusable stops simply has nobody subscribed to answer it.
    public func advanceTestFocus() {
        testFocusTick += 1
    }

    /// Requests one activation of the walk's current stop. Harmless with no
    /// claimant for the same reason as the hop — and with a claimant whose
    /// walk points at nothing yet, equally harmless: there is no stop to
    /// fire.
    public func advanceTestActivation() {
        testActivateTick += 1
    }
    #endif

    /// The one copy an earlier restore left to undo itself, as the last
    /// `refreshUndoAvailability` read it — the due screen's undo card hangs
    /// its visibility on this (drawn from the same stat the menu greys
    /// from), nil meaning "no way back to offer".
    public private(set) var undoBackupPath: String?

    /// Re-reads the one command availability the app can know before being
    /// asked: "Undo Last Restore" has something to act on exactly while the
    /// last restore's safety copy exists — and the card and the menu grey-out
    /// are the same fact seen twice, so one read feeds both. Callers that
    /// restore — or that delete the file behind the copy — call this; the
    /// router's own rule that unavailability never mutes `invoke` covers the
    /// file vanishing by hand between the menu being drawn and the click.
    public func refreshUndoAvailability() {
        // `try?` of an optional-returning call doubles the optional; `?? nil`
        // flattens it (`startSchedule`'s rule), so a path that cannot be read
        // says "no card, greyed menu" rather than pretending to know.
        let path = (try? service.restoreBackupPath()) ?? nil
        undoBackupPath = path
        router.setAvailable(.undoRestore, path != nil)
    }

    /// The move a due-queue row makes: the detail goes to People and shows
    /// *this* person, the two moves one property cannot carry alone (see
    /// `selectedPersonId`). The People screen consumes it when it exists;
    /// until then the selection alone is the observable half, and tests pin
    /// both.
    public func showPerson(id: Int64) {
        selection = .people
        selectedPersonId = id
    }

    /// Opens the person form — for an add with no id (the ⌘N command, the
    /// new-person door) or for editing that person (the detail's edit
    /// button). Presentation is the model's because the command that
    /// opens the sheet and the sheet that closes itself must agree on one
    /// flag, and last-claim-wins routing means the command lives here anyway.
    public func presentPersonForm(editing id: Int64? = nil) {
        personFormPersonId = id
        personFormPresented = true
    }

    /// Submits the form — one form, two lives, the long-standing rule
    /// kept: with an id it is `updatePerson` and says nothing (the save
    /// popped back silently; the changed row was the report), without one it
    /// is `createPerson` and reports `Added \(name)` (words verbatim).
    /// Closing and the revision bump happen
    /// whichever way it went — the sheet always goes away and the screens
    /// always re-read.
    ///
    /// The draft's series fields — start day and hour — are the form's own:
    /// the form prefills them from the stored person and the pickers edit
    /// them, so a save carries exactly what the form shows. `update_person`
    /// overwrites every field the draft names, which is why the form must
    /// load them first; an untouched form re-sends what it read, which is a
    /// no-op by construction.
    public func submitPerson(draft: PersonDraft) throws {
        if let id = personFormPersonId {
            _ = try service.updatePerson(id: id, draft: draft)
        } else {
            let created = try service.createPerson(draft: draft)
            publish("Added \(created.name)")
        }
        personFormPresented = false
        personFormPersonId = nil
        dataRevision += 1
    }

    /// The archive sheet's confirm: out of the queue and the list, nothing
    /// said — confirming used to pop back to the home screen in silence, the
    /// vanishing row being the whole report. History stays
    /// searchable because archiving is a flag, not a deletion; the core owns
    /// that and this only flips it.
    /// Dismissing a due entry skips that due slot, removing the person from
    /// the queue until the next unsettled slot. The skip itself is the core's,
    /// and this only bumps the revision so every split view re-reads.
    public func dismissDue(personId: Int64, dueOn: CalendarDay) throws {
        try service.skipOccurrence(personId: personId, date: dueOn)
        dataRevision += 1
    }

    public func archivePerson(id: Int64) throws {
        try service.setPersonArchived(id: id, archived: true)
        dataRevision += 1
    }

    /// The archived list's restore — archive's mirror with the one word
    /// attached: restoring has always said 'Restored \(name)' after flipping
    /// the flag back, and the sentence arrives here as a banner. The name is
    /// read first because the sentence names the person
    /// who just came back.
    public func restorePerson(id: Int64) throws {
        let person = try service.getPerson(id: id)
        try service.setPersonArchived(id: id, archived: false)
        publish("Restored \(person.name)")
        dataRevision += 1
    }

    // The person detail's mutations — clearing the selection, the item
    // row's four buttons, the rename and meeting-edit guards,
    // and the meeting delete. All of them are thin over the service with the
    // revision bump every split view watches; the words they say (usually
    // none) keep the same rule: silence where the moved row is the report.

    /// Stay in People, select nobody — `showPerson`'s mirror: what a
    /// confirmed archive from the detail does, since the archived person
    /// leaves the list the selection pointed into.
    public func showPersonList() {
        selection = .people
        selectedPersonId = nil
    }

    /// The open row's Complete button: the crossing is the core's (`done_at`
    /// and all), the report is silence — the screen re-reads and lets
    /// the row moving between sections be the whole news.
    public func completeItem(id: Int64) throws {
        _ = try service.completeItem(id: id)
        dataRevision += 1
    }

    /// Carry over: same shape — the core tallies the carry (`carry_count`,
    /// which the detail row shows as 'carried ×N'), this only bumps what
    /// makes the lists re-read.
    public func carryItem(id: Int64) throws {
        _ = try service.carryItem(id: id)
        dataRevision += 1
    }

    /// Reopen: done's mirror under the same silence.
    public func reopenItem(id: Int64) throws {
        _ = try service.reopenItem(id: id)
        dataRevision += 1
    }

    /// Pin/unpin: the flag is the core's, both directions; the detail's row
    /// sorts pinned first, which is why the bump matters here too.
    public func setItemPinned(id: Int64, pinned: Bool) throws {
        _ = try service.setItemPinned(id: id, pinned: pinned)
        dataRevision += 1
    }

    /// The edit-item sheet's save, guard first: the trimmed text is checked
    /// before anything is sent, and 'An item needs text' is said when
    /// there was none — refusal writes nothing and bumps nothing, so the
    /// sheet can stay open on the words. Otherwise the *trimmed* text is
    /// what gets stored, and the save itself says nothing.
    @discardableResult
    public func renameItem(id: Int64, text: String) throws -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            publish("An item needs text")
            return false
        }
        _ = try service.editItemText(id: id, text: trimmed)
        dataRevision += 1
        return true
    }

    /// The edit-item sheet's note save: the field is free form, so a blank is
    /// legal — the core stores it as "no note" — and the save, like its
    /// siblings, says nothing on its own.
    public func setItemComment(id: Int64, comment: String) throws {
        _ = try service.setItemComment(id: id, comment: comment)
        dataRevision += 1
    }

    /// The sentence the last `parseMeetingForm` refusal stored, nil after a
    /// parse that passed. The meeting sheets are modal and the report banners
    /// float over the window *beneath* them, so a refusal spoken only through
    /// the queue is invisible while a sheet is up — the sheet reads this after
    /// a `false` answer and draws the sentence in-body. Every parse clears it:
    /// a refusal never outlives the attempt that earned it.
    public private(set) var lastFormRejection: String?

    /// The form parse both meeting saves share, in the long-standing order
    /// — summary before duration, the order the refusals appeared. A refusal
    /// stores its one sentence in `lastFormRejection` and answers nil, because
    /// the caller must write nothing and bump nothing so its sheet stays open
    /// on the words. What comes back is what the store gets: the summary
    /// trimmed, the duration as minutes or genuinely nil — empty means *no*
    /// duration, not zero — and a channel blanked to nil once it trimmed away.
    private func parseMeetingForm(
        summary: String,
        durationText: String,
        channel: String?
    ) -> (summary: String, durationMin: Int64?, channel: String?)? {
        lastFormRejection = nil
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSummary.isEmpty else {
            lastFormRejection = "A summary is required"
            return nil
        }
        let trimmedDuration = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
        var durationMin: Int64?
        if !trimmedDuration.isEmpty {
            guard let parsed = Int64(trimmedDuration) else {
                lastFormRejection = "Duration must be a number"
                return nil
            }
            durationMin = parsed
        }
        let trimmedChannel = channel?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmedSummary, durationMin, (trimmedChannel?.isEmpty ?? true) ? nil : trimmedChannel)
    }

    /// The meeting edit's save, guards first and in the long-standing order
    /// — the shared `parseMeetingForm` stores the refusals' sentences now: an empty
    /// summary first, a duration that is neither empty nor a whole number
    /// second. The accepted path rebuilds the whole row, because
    /// `updateMeeting` rewrites it: identity fields (id, person, creation
    /// instant) and the stored `updated_at` ride through from
    /// `getMeeting` — the store stamps that one itself — while the form's
    /// fields land as sent: summary trimmed by the shared parse, the
    /// note fields *raw* (passed untrimmed), a blanked channel stored as
    /// nil. Success says nothing; the sheet just goes away.
    @discardableResult
    public func saveMeeting(
        id: Int64,
        summary: String,
        durationText: String,
        channel: String?,
        notes: MeetingNotes,
        occurredAt: Date
    ) throws -> Bool {
        try saveMeeting(id: id, summary: summary, durationText: durationText, channel: channel,
                        fieldValues: notes.fieldValues, occurredAt: occurredAt)
    }

    @discardableResult
    public func saveMeeting(
        id: Int64,
        summary: String,
        durationText: String,
        channel: String?,
        fieldValues: [String: String],
        occurredAt: Date
    ) throws -> Bool {
        guard let form = parseMeetingForm(summary: summary, durationText: durationText, channel: channel) else {
            return false
        }
        let stored = try service.getMeeting(id: id)
        var updated = stored
        updated.occurredAt = occurredAt
        updated.durationMin = form.durationMin
        updated.channel = form.channel
        updated.summary = form.summary
        for index in updated.fields.indices {
            let key = updated.fields[index].key
            if let value = fieldValues[key] { updated.fields[index].value = value }
        }
        _ = try service.updateMeeting(updated)
        dataRevision += 1
        // The Obsidian export's door, with the row as it stood in hand — the
        // moved-file rule's raw material.
        syncObsidianMeeting(id: stored.id, previous: stored)
        return true
    }

    /// Read once when the record form opens. Its warning belongs inside the
    /// sheet; a later open re-reads the file and clears any previous warning.
    public private(set) var schemaWarning: String?

    public func recordFields() throws -> [MeetingField] {
        schemaWarning = nil
        let schema = try service.schema()
        schemaWarning = schema.warning
        return schema.fields.map { MeetingField(key: $0.key, label: $0.label, email: $0.email, value: "") }
    }

    /// The record screen's save: the same two guards in the same order —
    /// literally the same parse as `saveMeeting`'s now, `parseMeetingForm`
    /// storing both refusals' sentences — and then `createMeeting` with the form's
    /// freshly typed item texts. Item rows trim and blanks drop before
    /// sending (the core also skips blanks, so the words that survive are
    /// the same either way — the unit test names them). The note
    /// fields ride *raw*, as `saveMeeting`'s do; a blanked channel goes
    /// nil inside the shared parse. A refusal writes nothing and bumps
    /// nothing, so the sheet can stay open on the words; success says
    /// nothing, because the sheet just goes away.
    @discardableResult
    public func recordMeeting(
        personId: Int64,
        summary: String,
        durationText: String,
        channel: String?,
        notes: MeetingNotes,
        occurredAt: Date,
        itemTexts: [String]
    ) throws -> Bool {
        try recordMeeting(personId: personId, summary: summary, durationText: durationText,
                          channel: channel, occurredAt: occurredAt, itemTexts: itemTexts,
                          fieldValues: notes.fieldValues)
    }

    @discardableResult
    public func recordMeeting(
        personId: Int64,
        summary: String,
        durationText: String,
        channel: String?,
        occurredAt: Date,
        itemTexts: [String],
        fields: [MeetingField]? = nil,
        fieldValues: [String: String] = [:]
    ) throws -> Bool {
        guard let form = parseMeetingForm(summary: summary, durationText: durationText, channel: channel) else {
            return false
        }
        let items = itemTexts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var snapshot = try fields ?? recordFields()
        for index in snapshot.indices {
            if let value = fieldValues[snapshot[index].key] { snapshot[index].value = value }
        }
        let created = try service.createMeeting(
            draft: MeetingDraft(
                personId: personId,
                occurredAt: occurredAt,
                durationMin: form.durationMin,
                channel: form.channel,
                summary: form.summary,
                fields: snapshot,
                newActionItems: items
            )
        )
        dataRevision += 1
        // The Obsidian export's door: the recorded 1:1 rides into the vault
        // right behind the row, nothing carried as previous — a record moves
        // no file.
        syncObsidianMeeting(id: created.id, previous: nil)
        return true
    }

    /// The delete dialog's confirm: the meeting goes, its items stay (the
    /// core's delete leaves spawned rows on the person's list — the dialog
    /// says so), and nothing is said — confirming goes into silence.
    public func deleteMeeting(id: Int64) throws {
        try service.deleteMeeting(id: id)
        dataRevision += 1
    }

    /// The Obsidian export's door: a successful save syncs that meeting, and
    /// a failed sync is a published problem — the save itself already landed
    /// in the database, and a vault that cannot be reached must never un-land
    /// it. No folder chosen is silence, not a problem: the engine answers it
    /// that way itself. A delete syncs nothing — the file is the user's to
    /// keep, by their own choice.
    private func syncObsidianMeeting(id: Int64, previous: Meeting?) {
        do {
            try obsidianSync.syncMeeting(id: id, previous: previous)
        } catch {
            publishProblem("Obsidian sync: \(error)")
        }
    }

    /// The one sentence a batch of attempts tells: their lines with the
    /// separator the banners have always read. Both refresh results join
    /// through here — what differs between them was never the joining but
    /// what an empty pass is worth.
    private static func joined(_ attempts: [FeedAttempt]) -> String {
        attempts.map(\.line).joined(separator: " · ")
    }

    /// The home-screen ⌘R handler, sentence for sentence as it has always
    /// been answered, in the long-standing order: the missing
    /// schedule outranks everything, then a pass already running, then the
    /// feeds there are to try, and finally what the pass made of the try —
    /// failures joined, nothing-fetched pointing at the card, ordinary lines
    /// joined. Deliberately never `force`: the due-only pass is what lets the
    /// quiet "nothing was fetched" branch exist at all.
    public func refreshFeedsFromHome() async {
        guard refresher.policy.scheduled else {
            publish("There is no feed schedule here to refresh")
            return
        }
        guard !refresher.running else {
            publish("Already fetching — open the feeds tab to see which")
            return
        }
        // A `listFeeds` throw means the database itself is broken; answering
        // "no feeds" here is the honest fall-through because the pass would
        // hit the same wall a moment later with its own loud problem line.
        let fetchable = ((try? service.listFeeds()) ?? []).filter(isFetchable)
        guard !fetchable.isEmpty else {
            publish("No URL feed is stored, so there is nothing to fetch")
            return
        }
        let attempts = await refresher.refreshPass()
        let failed = attempts.filter(\.failed)
        if !failed.isEmpty {
            publishProblem(Self.joined(failed))
            return
        }
        guard !attempts.isEmpty else {
            publishProblem("Nothing was fetched — see the card on this screen")
            return
        }
        publish(Self.joined(attempts))
    }

    /// The feeds tab's shared refresh body, which
    /// both the fetch-all button and the ⌘R handler call after their own
    /// guards. FORCED, so recently-checked feeds are fetched too; a failed
    /// join is a problem, an empty forced pass is
    /// quiet (nobody pressed into an emptiness the card would explain), and
    /// success is joined ordinary.
    public func refreshAll() async {
        let attempts = await refresher.refreshPass(force: true)
        let failed = attempts.filter(\.failed)
        if !failed.isEmpty {
            publishProblem(Self.joined(failed))
            return
        }
        // Quiet on purpose: forced means the list was the due-set's floor,
        // so nobody pressed into an emptiness the card would explain.
        guard !attempts.isEmpty else { return }
        publish(Self.joined(attempts))
    }

    /// The feeds-tab ⌘R handler: no schedule guard — the buttons on this
    /// tab
    /// are the manual version of the schedule's attempts and answer even
    /// under "never" — a running pass points at the spinners here rather
    /// than at another screen, and everything after the guards is the
    /// button's own body, delegated.
    public func refreshFeedsFromFeeds() async {
        guard !refresher.running else {
            publish("Already fetching — the spinners say which")
            return
        }
        // `refreshFeedsFromHome`'s honest fall-through: a `listFeeds` throw
        // means the database itself is broken, and the pass would hit the
        // same wall a moment later with its own loud problem line.
        let fetchable = ((try? service.listFeeds()) ?? []).filter(isFetchable)
        guard !fetchable.isEmpty else {
            publish("No URL feed is stored, so there is nothing to fetch")
            return
        }
        await refreshAll()
    }

    /// One feed's row button, branching
    /// red-versus-plain on the attempt it got back. A busy feed answers
    /// through the same branch as an ordinary line (the refresher's busy
    /// attempt is not a failure), which is the long-standing behavior too.
    public func refreshOneFeedFromFeeds(_ feed: CalendarFeed) async {
        let attempt = await refresher.refreshOne(feed)
        if attempt.failed {
            publishProblem(attempt.line)
        } else {
            publish(attempt.line)
        }
    }

    /// The interval picker's setter: the store FIRST — a refusal (the core's
    /// bounds, or a broken database) publishes the core's own sentence and
    /// moves nothing, not the store and not the live schedule — the schedule
    /// re-arms only after the store accepted, as it always has. On
    /// success the schedule re-arms through `startSchedule`'s store read, so
    /// the choice is live without a relaunch. Returns whether it took, so
    /// the picker's binding can refuse to move on a refusal.
    @discardableResult
    public func chooseFeedInterval(minutes: Int64?) -> Bool {
        do {
            try service.setFeedRefreshMinutes(minutes: minutes)
        } catch {
            publishProblem("\(error)")
            return false
        }
        startSchedule()
        return true
    }
}

/// A meeting's four note fields as one value — the record and edit sheets
/// grow a seventh parameter otherwise, and one struct keeps the signature
/// readable and gives the tests one value to assert. All four ride raw
/// (untrimmed, blanks legal): blank means "nothing written there", the
/// state the single notes field has always been in.
public struct MeetingNotes: Equatable, Sendable {
    public var roses: String
    public var thorns: String
    public var helpNeeded: String
    public var otherNotes: String

    fileprivate var fieldValues: [String: String] {
        ["roses": roses, "thorns": thorns, "help_needed": helpNeeded, "other_notes": otherNotes]
    }

    public init(
        roses: String = "",
        thorns: String = "",
        helpNeeded: String = "",
        otherNotes: String = ""
    ) {
        self.roses = roses
        self.thorns = thorns
        self.helpNeeded = helpNeeded
        self.otherNotes = otherNotes
    }
}

/// What the restore/undo confirmation sheet shows: what the file claims, what
/// the database holds, which of the two flows asked, and the file's own text.
/// The sheet decides nothing itself — title, stamp sentence and button word
/// are all functions of these four, carried as a payload because the
/// presenter has already read
/// and checked the file before the sheet exists).
public struct RestorePrompt: Identifiable {
    /// `.sheet(item:)`'s identity — fresh per prompt, so two prompts in a
    /// row are two presentations even when their numbers match.
    public let id = UUID()
    public let preview: RestorePreview
    public let live: TableCounts
    public let undo: Bool
    /// The exact bytes `checkRestoreJson` answered for: confirm restores
    /// *these*, not whatever the path holds by then (the checked text is held
    /// across the dialog for exactly this reason).
    public let text: String

    public init(preview: RestorePreview, live: TableCounts, undo: Bool, text: String) {
        self.preview = preview
        self.live = live
        self.undo = undo
        self.text = text
    }
}
