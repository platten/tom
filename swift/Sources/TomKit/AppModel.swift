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
