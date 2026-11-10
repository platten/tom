import Foundation
import Observation

/// The app's one lifetime object: the database, the command router, the feed
/// schedule and the report stack, hanging off one main-actor object that
/// lives exactly as long as the application does.
///
/// `main.dart` spread these across the launch itself — build the service,
/// build the refresher on the stored policy *rather than corrected afterwards*,
/// hold the scope that is never disposed, hand everything to the widget tree,
/// and start the schedule only after `runApp`, "so a widget test that pushes a
/// screen must never find itself fetching over the network." Each of those
/// carried a comment explaining why the thing belonged to the application and
/// not to any screen; here the answers are the same and the *type* is where
/// they live: being held for the whole run is what this object is.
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
    public let reports: ReportQueue

    /// The section on screen, or nil for nothing in particular — the rail
    /// needs a value to light up, and nil is the honest answer for the first
    /// beat and for any future window that shows no section at all.
    public var selection: TomSection?

    /// Which person the People section should be showing, nil meaning "the
    /// list itself". Set by `showPerson` — the move a due-queue row makes —
    /// and read by the People screen (Task 10) the way Dart's home screen
    /// handed a tapped person to `_PeopleScreen` via a pushed route: the
    /// native shell has no route to push, so the *person* rides along in
    /// the model while the *section* rides in `selection`.
    public var selectedPersonId: Int64?

    /// Whether the person form sheet is showing. The shell hosts one sheet
    /// (Task 10) and the ⌘N command opens it — the Flutter dialog route's
    /// native equivalent, so the command and any future on-screen add button
    /// set this instead of each holding their own presentation.
    public var personFormPresented = false

    /// Which person the form is editing, nil meaning "a new person". The
    /// whole difference between the form's two lives — `home_screen.dart`'s
    /// FAB made an add and `_PeopleScreen`'s edit button made an update, and
    /// the form itself (`person_form.dart`'s `initial`) was one widget
    /// deciding from exactly this bit of information.
    public var personFormPersonId: Int64?

    /// Bumped whenever rows the screens show have changed through the model.
    /// Dart's home screen refreshed the queue and the people list in one
    /// `_refresh`, because they shared a screen; the split views cannot, so
    /// they watch this counter instead — archiving someone due removes them
    /// from the queue, and only a shared signal makes both views agree.
    public private(set) var dataRevision = 0

    public init(
        bridge: Bridge,
        service: TomService,
        scheduler: any FeedScheduling = SystemFeedScheduler(),
        fetcher: any FeedFetching = FeedFetcher(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.bridge = bridge
        self.service = service
        self.router = CommandRouter()
        self.reports = ReportQueue()
        self.refresher = FeedRefresher(
            service: service,
            fetcher: fetcher,
            scheduler: scheduler,
            now: now
        )
        refreshUndoAvailability()
    }

    /// Turns the feed schedule on. Deliberately not part of `init`: Dart's
    /// rule was that `start()` is called only from `main`, never from a
    /// widget, and that rule is what kept its widget tests off the network.
    /// The same rule keeps this refresher inert in every view test here —
    /// constructing a screen must never fetch, and *starting* stays a call
    /// the application entry point makes once.
    ///
    /// The policy is set before the start, for the reason `main.dart` spelled
    /// out when it read `feed_refresh_minutes` before even constructing the
    /// refresher: "constructing one at the default hour and then telling it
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
    }

    /// Reports one sentence to the user, stacked under anything still up.
    public func publish(_ text: String) {
        reports.publish(Report(text: text))
    }

    /// Bumped once per requested hop; screens observe it and check
    /// ownership before moving their walk. The counter itself rides every
    /// build so the views' `onChange` of it compiles in release — but only
    /// the debug router below ever bumps it, so in release the observation
    /// never fires and behaviour is untouched.
    ///
    /// The walk it drives is *logical*, not AppKit focus: on this SDK no
    /// focus write in a split detail sticks after a programmatic navigation
    /// while the rail holds first responder (the ledger's Task 10 spike
    /// rulings), so each screen keeps its walk position in its own `@State`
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
    // content (`TomAppSession`'s Task 8 rulings, confirmed by the Task 10
    // hierarchy dump), so a UI test cannot walk a screen's controls the way
    // a user does — and the spikes' final finding is worse: after a
    // programmatic split navigation *no* focus write lands in a detail at
    // all while the rail holds first responder (`@FocusState` writes and
    // `.defaultFocus` both read back nil, the ledger's Task 10 rulings). So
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
    // and hands back when it closes.
    private var testFocusTokens: [UUID] = []

    /// Records that a visible screen owns the focus walk until it releases
    /// or something claims on top of it.
    public func claimTestFocus() -> UUID {
        let token = UUID()
        testFocusTokens.append(token)
        return token
    }

    /// Ends a claim; releasing the top hands the walk to the screen under it.
    public func releaseTestFocus(_ token: UUID) {
        testFocusTokens.removeAll { $0 == token }
    }

    /// Whether `token` is the topmost claim — true only for the view that
    /// should answer the next hop.
    public func isTestFocusOwner(_ token: UUID) -> Bool {
        testFocusTokens.last == token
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

    /// Re-reads the one command availability the app can know before being
    /// asked: "Undo Last Restore" has something to act on exactly while the
    /// last restore's safety copy exists. Callers that restore — or that
    /// delete the file behind the copy — call this; the router's own rule
    /// that unavailability never mutes `invoke` covers the file vanishing by
    /// hand between the menu being drawn and the click.
    public func refreshUndoAvailability() {
        router.setAvailable(.undoRestore, (try? service.restoreBackupPath()) != nil)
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

    /// Opens the person form — for an add with no id (the ⌘N command, live's
    /// FAB) or for editing that person (Task 11's detail button, live's
    /// `edit-person`). Presentation is the model's because the command that
    /// opens the sheet and the sheet that closes itself must agree on one
    /// flag, and last-claim-wins routing means the command lives here anyway.
    public func presentPersonForm(editing id: Int64? = nil) {
        personFormPersonId = id
        personFormPresented = true
    }

    /// Submits the form — one form, two lives, Dart's `person_form.dart` rule
    /// kept: with an id it is `updatePerson` and says nothing (live's save
    /// popped back silently; the changed row was the report), without one it
    /// is `createPerson` and snacks `Added \(name)` (`home_screen.dart`'s
    /// `_addPerson`, words verbatim). Closing and the revision bump happen
    /// whichever way it went — the sheet always goes away and the screens
    /// always re-read.
    ///
    /// The anchor rides with the *stored* person, not the draft: the form has
    /// no anchor control (ledgered ruling — neither did live's), so whatever
    /// the draft claims about its anchor day is overwritten with what is on
    /// the row. `update_person` needs a whole draft and would otherwise
    /// re-anchor on whatever default the form happened to carry — this is the
    /// one line that makes "the update carries the anchor through" a
    /// guarantee instead of good manners.
    public func submitPerson(draft: PersonDraft) throws {
        if let id = personFormPersonId {
            var carried = draft
            carried.cadenceAnchor = try service.getPerson(id: id).cadenceAnchor
            _ = try service.updatePerson(id: id, draft: carried)
        } else {
            let created = try service.createPerson(draft: draft)
            publish("Added \(created.name)")
        }
        personFormPresented = false
        personFormPersonId = nil
        dataRevision += 1
    }

    /// The archive sheet's confirm: out of the queue and the list, nothing
    /// said — live's `confirm-archive` popped back to the home screen without
    /// a snackbar, the vanishing row being the whole report. History stays
    /// searchable because archiving is a flag, not a deletion; the core owns
    /// that and this only flips it.
    public func archivePerson(id: Int64) throws {
        try service.setPersonArchived(id: id, archived: true)
        dataRevision += 1
    }

    /// The archived list's restore — archive's mirror with the one word
    /// attached: `home_screen.dart`'s `_restore` snacked 'Restored \(name)'
    /// after flipping the flag back, and the snackbar arrives with Task 15's
    /// banners. The name is read first because the sentence names the person
    /// who just came back.
    public func restorePerson(id: Int64) throws {
        let person = try service.getPerson(id: id)
        try service.setPersonArchived(id: id, archived: false)
        publish("Restored \(person.name)")
        dataRevision += 1
    }

    /// The home-screen ⌘R handler, ported sentence-for-sentence from
    /// `home_screen.dart`'s `_refreshFeeds`, in the Dart order: the missing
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
            publish("Already fetching — open the feeds screen to see which")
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
            publish(failed.map(\.line).joined(separator: " · "))
            return
        }
        guard !attempts.isEmpty else {
            publish("Nothing was fetched — see the card on this screen")
            return
        }
        publish(attempts.map(\.line).joined(separator: " · "))
    }
}
