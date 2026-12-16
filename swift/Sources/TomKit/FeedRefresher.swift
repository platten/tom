import AppKit
import Foundation
import Observation

// The wording for why each rule exists is load-bearing — the reason *is*
// the rule —
// and every sentence a user can read (`up to date`, `already fetching that one`,
// `could not record the attempt`) is tested prose, asserted byte for byte.

/// When to ask a feed's source again. One interval governs the whole app, since
/// a 1:1 tracker's calendar data cannot meaningfully change faster than a
/// meeting can be booked; `startupDelay` exists so the first paint is not
/// competing with a network round trip.
///
/// A nil `interval` is a choice the user made — "never on its own" — and not a
/// missing value: that is why this is a type of its own rather than an optional
/// number sitting on the refresher.
public struct FeedRefreshPolicy: Sendable {
    /// How often to check on its own, in seconds, or nil for never.
    public let interval: TimeInterval?
    public let startupDelay: TimeInterval

    public init(interval: TimeInterval? = 3600, startupDelay: TimeInterval = 4) {
        self.interval = interval
        self.startupDelay = startupDelay
    }

    /// What a stored choice asks for: the minutes as Rust keeps them, or nil
    /// for the row that means never. The unit lives here and not in Rust, so
    /// the options a screen offers are the only place a number and a duration
    /// are ever tied together — and the round trip back is `storedMinutes`.
    public init(storedMinutes: Int64?) {
        self.interval = storedMinutes.map { Double($0) * 60 }
        self.startupDelay = 4
    }

    /// The same choice in the shape the store keeps it in, so a schedule read
    /// at launch can be compared with one written by a dropdown.
    public var storedMinutes: Int64? { interval.map { Int64($0 / 60) } }

    /// Whether anything will ever ask by itself.
    public var scheduled: Bool { interval != nil }

    public func isDue(_ feed: CalendarFeed, now: Date) -> Bool {
        isFeedDue(lastCheckedAt: feed.lastCheckedAt, now: now, interval: interval)
    }

    /// The URL feeds that are due. Everything skipped is either fresh or a
    /// pasted file, which has no source to ask.
    public func dueAmong(_ feeds: [CalendarFeed], now: Date) -> [CalendarFeed] {
        feeds.filter { isFetchable($0) && isDue($0, now: now) }
    }
}

/// Only URL feeds can be fetched; a pasted file feed has nothing to fetch from.
public func isFetchable(_ feed: CalendarFeed) -> Bool {
    feed.sourceKind == .url
}

/// A feed is due when the app checks on a schedule at all, and when nothing has
/// ever asked its source or the last ask is `interval` old. Reading the *check*
/// stamp rather than the sync stamp is the whole point: a feed whose server
/// answers 304 for a month has a sync stamp from that month and would otherwise
/// be fetched on every pass forever, and one that answers 500 would be retried
/// on every pass too.
///
/// A nil interval answers "not due" rather than throwing or fetching: the chosen
/// "never" then stops every automatic path through the one rule they all already
/// consult, instead of needing a second flag somewhere else to agree.
public func isFeedDue(
    lastCheckedAt: Date?,
    now: Date,
    interval: TimeInterval?
) -> Bool {
    guard let interval else { return false }
    guard let lastCheckedAt else { return true }
    return now.timeIntervalSince(lastCheckedAt) >= interval
}

/// One feed's fetch, reported however it ended. `error` is set when the attempt
/// did not work, so that a screen can show it in red while an unattended pass
/// just files it away. Deliberately not `Sendable`: an attempt is a line handed
/// to whoever asked, on the main actor, and never travels.
public struct FeedAttempt {
    public let line: String
    public let error: (any Error)?

    public init(line: String, error: (any Error)? = nil) {
        self.line = line
        self.error = error
    }

    public var failed: Bool { error != nil }
}

/// Why a feed's last attempt did not work, as the home screen shows it. The
/// label travels with it because the home screen does not read the feed list
/// just to name one problem.
public struct FeedProblem: Sendable, CustomStringConvertible {
    public let label: String
    public let message: String

    /// Nil only for a pass that never got as far as any feed — the feed list
    /// itself could not be read. Per-feed problems always carry their id.
    public let feedId: Int64?

    public init(label: String, message: String, feedId: Int64? = nil) {
        self.label = label
        self.message = message
        self.feedId = feedId
    }

    public var description: String { "\(label): \(message)" }
}

/// Fetches URL feeds: shortly after launch, once per interval, on resume, and
/// when a screen asks. A policy with no interval does only the last of those —
/// "never" stops the schedule, not the button.
///
/// It exists because nobody should have to press a button for the calendar to be
/// current, and because the automatic and the manual path have to agree about
/// the things that are easy to get wrong: stamping the attempt even when the
/// answer was 304 or a failure, never running two passes at once, carrying on
/// past a feed that is broken, and using the etag in the row as it is now
/// rather than the one read at the start.
///
/// `start()` is what turns the schedule on, and only the application calls it —
/// a view must not find itself making network requests by constructing one.
///
/// The schedule is armed through an injected `FeedScheduling` against an
/// injected `now` — production passes `SystemFeedScheduler` (main-runloop
/// Foundation `Timer`s) and `Date.init`, and a test passes a fake scheduler
/// plus a frozen instant, which is what makes "tomorrow" testable. Every
/// mutation still runs on the main actor, so the whole class is main-thread:
/// `@unchecked Sendable` records that discipline (the cancellations and the
/// observer are also `nonisolated(unsafe)` so `deinit`, which is nonisolated,
/// may tear them down — legal because the last release happens on the main
/// thread like everything else here). Foundation `Timer`s cannot see the
/// machine being asleep, which is why an `NSWorkspace` wake notification is
/// hooked too: coming back from an hour asleep is the case the
/// interval cannot see, since no timer fires while the app is suspended —
/// `resumeFromSleep` is what the observer calls, visible to tests so the wake
/// path can be nudged without putting the machine to sleep. Whether anything
/// is actually stale is `isFeedDue`'s question, so resuming twice a minute
/// fetches nothing. A chosen "never" is not a schedule waking up, so it does
/// not fetch either.
@Observable
@MainActor
public final class FeedRefresher: @unchecked Sendable {
    public let service: TomService
    let fetcher: any FeedFetching

    /// The schedule in force. Read-only here on purpose: changing it has to
    /// re-arm the timers as well, which is `setPolicy`'s job.
    public private(set) var policy: FeedRefreshPolicy

    public private(set) var running = false
    public private(set) var busyIds: Set<Int64> = []
    public private(set) var lastPassAt: Date?
    public private(set) var passProblem: FeedProblem?

    /// Per-feed complaints in first-seen order: a feed that heals and breaks
    /// again moves to the end, which is right, since its complaint is newer; a
    /// feed that only keeps failing holds its place. In memory only, on purpose:
    /// a restart runs a pass within seconds of launch and finds out again by
    /// itself, whereas a stamp in the database would keep a long-since-fixed
    /// server looking broken across upgrades.
    public private(set) var feedProblems: [FeedProblem] = []

    /// The complaints in order — a pass that could not run at all leads the
    /// list: there would be nothing else on screen to explain it.
    public var problems: [FeedProblem] {
        if let passProblem { [passProblem] + feedProblems } else { feedProblems }
    }

    // Plumbing, invisible to observation and reachable from `deinit`: a changed
    // cancellation or observer token is nothing a view should redraw for, and
    // `deinit` is nonisolated while the cancellations and the observer token
    // are not.
    @ObservationIgnored nonisolated(unsafe) private var periodSchedule: (any FeedScheduleCancellation)?
    @ObservationIgnored nonisolated(unsafe) private var startupSchedule: (any FeedScheduleCancellation)?
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored nonisolated(unsafe) private var started = false

    /// Who arms the passes; immutable and `Sendable`, so `deinit` and the
    /// nonisolated world may reach it without the dance above.
    @ObservationIgnored nonisolated private let scheduler: any FeedScheduling
    /// The clock every stamp reads — `Date.init` in production, a frozen
    /// instant in tests, and the one place this class learns what "now" is.
    @ObservationIgnored nonisolated private let now: @Sendable () -> Date

    public init(
        service: TomService,
        fetcher: any FeedFetching = FeedFetcher(),
        policy: FeedRefreshPolicy = FeedRefreshPolicy(),
        scheduler: any FeedScheduling = SystemFeedScheduler(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.service = service
        self.fetcher = fetcher
        self.policy = policy
        self.scheduler = scheduler
        self.now = now
    }

    deinit {
        // The same teardown as `dispose()`, spelled out because `dispose()` is
        // main-actor-isolated and cannot be called from here; under this
        // class's main-thread discipline the last release is a main-thread
        // event anyway, which is what `cancel`'s invalidation wants.
        // (Nothing to do about the fetcher: the app's `URLSession.shared`
        // has no close.)
        periodSchedule?.cancel()
        startupSchedule?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    /// Starts the schedule. Idempotent, because a caller that was handed one
    /// must not add a second timer to it.
    public func start() {
        guard !started else { return }
        started = true
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.resumeFromSleep() }
        }
        arm()
    }

    /// Hands the wake observer its one job, kept out of the notification block
    /// so the "never" check reads like the rule it is — and named so a test can
    /// call the wake path itself instead of putting the machine to sleep.
    func resumeFromSleep() async {
        guard policy.scheduled else { return }
        _ = await refreshPass(skipPaused: true)
    }

    /// Arms the schedule through the injected scheduler, if there is one to
    /// keep. Split out from `start()` because `setPolicy` has to do this part
    /// again without doing the observer part a second time.
    private func arm() {
        guard let interval = policy.interval else { return }
        // One pass soon after launch rather than at launch: the first frame
        // should not wait on a fetch. Then the interval takes over. Both are
        // the automatic shape: a feed a restore installed paused has not been
        // asked for by anyone here, so the pass skips it before fetching.
        startupSchedule = scheduler.schedule(
            interval: policy.startupDelay,
            repeats: false
        ) { [weak self] in
            Task { @MainActor in _ = await self?.refreshPass(skipPaused: true) }
        }
        periodSchedule = scheduler.schedule(
            interval: interval,
            repeats: true
        ) { [weak self] in
            Task { @MainActor in _ = await self?.refreshPass(skipPaused: true) }
        }
    }

    /// Changes the schedule while the app runs, so that choosing "never" takes
    /// effect now rather than at the next launch.
    ///
    /// Cancelling first, always: re-arming on top of an old schedule would leave
    /// the previous interval ticking forever, which is the same bug as a longer
    /// choice having no effect. The observer stays hooked — it does nothing
    /// while unscheduled, and unhooking it would make coming back depend on
    /// whether the app happened to be scheduled when it started.
    public func setPolicy(_ policy: FeedRefreshPolicy) {
        self.policy = policy
        periodSchedule?.cancel()
        periodSchedule = nil
        startupSchedule?.cancel()
        startupSchedule = nil
        if started { arm() }
    }

    /// Stops the schedule and unhooks the wake observer. The app lives as long
    /// as this object, so this is mostly for tests and any future teardown path;
    /// `deinit` runs the same cancellations whoever held it last.
    public func dispose() {
        scheduler.cancelAll()
        periodSchedule = nil
        startupSchedule = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        started = false
    }

    /// Fetches every due (or, with `force`, every) URL feed, one after another,
    /// and returns one `FeedAttempt` per feed.
    ///
    /// Sequentially, and reported per feed rather than as one alert each: a feed
    /// that fails does not stop the ones after it — one dead URL out of four is
    /// no reason to leave the other three stale.
    ///
    /// `skipPaused` is the scheduled/automatic shape of the pass: every feed
    /// whose source a restore installed paused is skipped before fetching,
    /// because nothing on this machine has asked to fetch it yet — only a
    /// successful sync lifts the pause, and a sync is the user approving the
    /// destination. The manual doors (a row's button, the forced fetch-all)
    /// leave it false: pressing fetch is the approval.
    @discardableResult
    public func refreshPass(force: Bool = false, skipPaused: Bool = false) async -> [FeedAttempt] {
        guard !running else { return [] }
        running = true
        var attempts: [FeedAttempt] = []
        do {
            let feeds = try service.listFeeds()
            // A feed deleted while we were idle cannot be refreshed, and its
            // old complaint must not sit on screen pointing at nothing.
            let known = Set(feeds.map(\.id))
            feedProblems.removeAll { problem in
                guard let id = problem.feedId else { return false }
                return !known.contains(id)
            }
            // The due set is computed once, from the list just read: a sync can
            // move a stamp, and recomputing per feed would let one pass chase
            // itself around feeds that only became due because of this pass.
            var targets: [CalendarFeed] = force
                ? feeds.filter(isFetchable)
                : policy.dueAmong(feeds, now: now())
            if skipPaused {
                // The pass-start list keeps a known-paused feed off the
                // network without asking; the attempt re-reads the pause at
                // fetch time, because a restore landing mid-pass can install
                // a pause this list never saw — and reuse a queued id for a
                // paused, different source. File feeds are never paused, so
                // the fetchable filter above already excludes them.
                let paused = Set(try service.listPausedFeeds())
                targets = targets.filter { !paused.contains($0.source) }
            }
            for feed in targets {
                attempts.append(await attempt(feed, skipPaused: skipPaused))
            }
            passProblem = nil
            lastPassAt = now()
        } catch {
            // The pass itself, not one feed: the feed list could not be read.
            // Not swallowable, since every feed's freshness would silently stop
            // changing.
            passProblem = FeedProblem(label: "Feeds", message: "\(error)")
        }
        running = false
        busyIds = []
        return attempts
    }

    /// Fetches one feed however long ago it was last asked — a button press.
    public func refreshOne(_ feed: CalendarFeed) async -> FeedAttempt {
        if busyIds.contains(feed.id) {
            return FeedAttempt(line: "\(feed.label): already fetching that one")
        }
        return await attempt(feed)
    }

    /// Fetches `listed`, syncs what came back and stamps the attempt. Never
    /// throws: the caller asked for a line to show, and an unattended pass has
    /// no context in which a throw would mean anything.
    ///
    /// `skipPaused` is the automatic shape of the pass, and the attempt
    /// re-reads the two facts the gate stands on at the door's own moment —
    /// the row's identity and its pause — because a restore landing mid-pass
    /// can hand a queued id to a different, paused source. The manual doors
    /// leave it false: pressing fetch is the approval.
    private func attempt(_ listed: CalendarFeed, skipPaused: Bool = false) async -> FeedAttempt {
        busyIds.insert(listed.id)
        var failure: (any Error)?
        var line: String
        do {
            // Re-read by id: syncing another feed can change what `list_feeds`
            // reports and a restore can take this row away while we fetch,
            // while the etag to send has to come from the row as it is now.
            let feed = try service.getFeed(id: listed.id)
            if skipPaused {
                // The row the pass listed is approved by its source: a
                // restore reusing the id for another source is a different
                // feed nobody approved here, and it fetches nothing.
                guard feed.source == listed.source else {
                    throw TomError(
                        message: "the feed changed while the pass was running — the fetch was not recorded")
                }
                // The pause list is re-read, not carried from the pass start:
                // a restore landing mid-pass installs pauses the pass never
                // saw.
                let paused = Set(try service.listPausedFeeds())
                guard !paused.contains(feed.source) else {
                    throw TomError(
                        message: "the feed arrived paused while the pass was running — a manual fetch is the approval")
                }
            }
            let result = try await fetcher.fetch(url: feed.source, etag: feed.etag)
            switch result {
            case .notModified:
                line = "\(feed.label): up to date"
            case let .fresh(text, etag):
                // Re-read by id before writing anything: a restore that ran
                // while we were fetching took this row away, and the write
                // must carry the row's identity as it stands now — a row
                // replaced under us with another source gets no write at all.
                // The door is by id as well: `syncFeedInto` refuses a feed
                // that is gone instead of recreating it by source, so even a
                // restore landing between this read and the sync cannot
                // resurrect the row with stale bytes.
                let current = try service.getFeed(id: listed.id)
                guard current.source == feed.source else {
                    throw TomError(
                        message: "the feed changed while it was being fetched — the fetch was not recorded")
                }
                if skipPaused {
                    // Completion must not clear a pause that landed
                    // mid-fetch: lifting the pause is the user's approval,
                    // and an unattended pass is not the user.
                    let paused = Set(try service.listPausedFeeds())
                    guard !paused.contains(current.source) else {
                        throw TomError(
                            message: "the feed arrived paused while the pass was running — a manual fetch is the approval")
                    }
                }
                let report = try service.syncFeedInto(
                    feedId: current.id,
                    icsText: text,
                    etag: etag
                )
                line = "\(feed.label): \(report.inserted) inserted, \(report.updated) updated"
            }
        } catch {
            failure = error
            line = "\(listed.label): \(error)"
        }
        // Whatever the answer was, we asked — and *asking* is what the next pass
        // reads. A 304 syncs nothing and a 500 syncs nothing, so without this
        // stamp both would be fetched again on the next tick, and the next,
        // forever.
        do {
            try service.markFeedChecked(id: listed.id, at: now())
        } catch {
            // Then the row is gone — a restore ran while we were fetching — and
            // what the server said is moot: the line has to say what is
            // actually true.
            failure = error
            line = "\(listed.label): could not record the attempt (\(error))"
        }
        if let failure {
            let problem = FeedProblem(label: listed.label, message: "\(failure)", feedId: listed.id)
            // Replace in place to keep first-seen order when a feed only keeps
            // failing; a fresh complaint goes at the end.
            if let index = feedProblems.firstIndex(where: { $0.feedId == listed.id }) {
                feedProblems[index] = problem
            } else {
                feedProblems.append(problem)
            }
        } else {
            feedProblems.removeAll { $0.feedId == listed.id }
        }
        busyIds.remove(listed.id)
        return FeedAttempt(line: line, error: failure)
    }
}
