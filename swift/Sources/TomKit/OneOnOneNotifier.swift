import Foundation
import UserNotifications

// The 1:1-time alert: one window read, one diff, a sixty-second tick. The
// notification side of it sits behind `NotificationArming` for the same
// reason the feed schedule does — a test cannot move the system's pending
// requests, but it can record its own.

/// Who can put a notification on the clock and take one off. Identifiers are
/// opaque to the system; this seam treats them the same way.
public protocol NotificationArming: Sendable {
    /// Puts a banner-plus-sound notification on the clock for `fireDate`.
    /// Arming an identifier that is already pending replaces it.
    func arm(identifier: String, fireDate: Date, title: String, body: String)

    /// Takes one pending notification off the clock. A no-op if absent.
    func cancel(identifier: String)

    /// Every identifier still pending.
    func pendingIdentifiers() -> Set<String>

    /// Merges the system's pending `tom.`-namespace identifiers into the
    /// arming's ledger — the seed that lets a relaunch's first diff judge
    /// requests a previous life armed — then calls `completion`. The ask is
    /// completion-delivered like the center's own; the fake calls it at once.
    func seedLedger(completion: @escaping @Sendable () -> Void)
}

/// The production arming: `UNUserNotificationCenter`, banner and the default
/// system sound.
///
/// The pending set is this object's own ledger, not a query of the center:
/// the center's API is completion-based (a synchronous ask would deadlock).
/// The ledger resets at launch while the system keeps and delivers armed
/// requests across termination — so `start()` seeds the ledger from the
/// center before the first diff, and `add` replacing a request of the same
/// identifier makes a re-arm of a live one harmless.
public final class SystemNotificationArming: NotificationArming, @unchecked Sendable {
    // The notification center exists only inside a real app process: the
    // unit-test host is a bare xctest process, where the center's accessors
    // trap (no bundle proxy). The tell is the bundle itself — an app's main
    // bundle is a `.app`; the test host's main bundle is a tool directory
    // (whose identifier resolves through to the developer tools, so the
    // identifier is not a usable test). Outside an app every call is a
    // no-op — the notifier's diff then arms and cancels a ledger that never
    // leaves the process, which is exactly the shape the tests want.
    private static let supported = Bundle.main.bundlePath.hasSuffix(".app")

    private let lock = NSLock()
    private var pending: Set<String> = []

    public init() {}

    /// Asks the user for banner-and-sound permission, once per install.
    public static func requestAuthorization() {
        guard supported else { return }
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func arm(identifier: String, fireDate: Date, title: String, body: String) {
        guard Self.supported else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // Calendar-date trigger, no repeat: the fire date is the event's own
        // start, recomposed whole on every pass.
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        )
        lock.withLock {
            _ = pending.insert(identifier)
        }
    }

    public func cancel(identifier: String) {
        guard Self.supported else { return }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [identifier])
        lock.withLock {
            _ = pending.remove(identifier)
        }
    }

    public func pendingIdentifiers() -> Set<String> {
        lock.withLock { pending }
    }

    public func seedLedger(completion: @escaping @Sendable () -> Void) {
        guard Self.supported else { completion(); return }
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            let ids = Set(requests.map(\.identifier)).filter { $0.hasPrefix("tom.") }
            self.lock.withLock { self.pending.formUnion(ids) }
            completion()
        }
    }
}

/// Keeps the coming 1:1s announced: every pass reads the next seven days and
/// leaves exactly one pending notification per event that has not started —
/// recurring occurrences by their `rec-` uid, stored rows by their id. A
/// skipped day, a moved series and a deleted 1:1 each lose their identifier
/// on the next pass; a moved 1:1 rings at its new time — `arm` replaces by
/// identifier, so a live one is re-armed in place and exactly one request
/// per event survives.
@MainActor
public final class OneOnOneNotifier {
    private let service: TomService
    private let arming: any NotificationArming
    private let scheduler: any FeedScheduling
    private let now: @Sendable () -> Date

    /// The window a pass reads, in seconds: seven days.
    private nonisolated static let window: TimeInterval = 7 * 86_400

    /// The tick, in seconds.
    private nonisolated static let tick: TimeInterval = 60

    public init(
        service: TomService,
        arming: any NotificationArming,
        scheduler: any FeedScheduling,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.service = service
        self.arming = arming
        self.scheduler = scheduler
        self.now = now
    }

    private var started = false

    /// Asks for permission once, seeds the ledger from the system (a previous
    /// life's requests outlive the process), runs the first pass when the
    /// seed lands, and arms the repeating tick — the tick only once the seed
    /// has landed, so the first diff judges the inherited requests and the
    /// first tick never beats the seed. Idempotent: the feed interval's
    /// setter re-arms the schedule through `AppModel.startSchedule`, and a
    /// second notifier would be a second timer and a second seed. Called from
    /// `AppModel.startSchedule` — the one place launched behavior is allowed
    /// to start.
    public func start() {
        guard !started else { return }
        started = true
        SystemNotificationArming.requestAuthorization()
        arming.seedLedger { [weak self] in
            guard let self else { return }
            // The tick is armed once the seed has landed — the first diff
            // judges the inherited requests, and the first tick never beats
            // the seed. The schedule call needs no hop: the scheduler is the
            // seam's own, and its actions arrive on the main actor itself.
            _ = self.scheduler.schedule(interval: Self.tick, repeats: true) { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
            Task { @MainActor in self.refresh() }
        }
    }

    /// One pass: read the window, diff against what is pending, arm and
    /// cancel the difference. A failed read is skipped silently — the next
    /// tick retries, and a database that cannot be reached is not a report.
    public func refresh() {
        let now = now()
        // A failed read is skipped whole — the next tick retries — so a
        // database that cannot be reached neither arms nor cancels: one bad
        // read must not retire an inherited reminder.
        guard let events = try? service.eventsBetween(
            start: now, end: now.addingTimeInterval(Self.window)
        ) else { return }

        // The desired set: one identifier per event that has not started.
        var desired: [String: (fireDate: Date, title: String, body: String)] = [:]
        for event in events where event.startAt > now {
            // Occurrences are not rows: they are addressed by the uid the
            // series generation hands them, and that uid moves with the day.
            // Stored rows — local and feed alike — are addressed by id.
            let identifier = event.kind == .recurring
                ? "tom.\(event.uid)"
                : "tom.evt-\(event.id)"
            desired[identifier] = (event.startAt, event.summary, Self.shortTime(event.startAt))
        }

        let pending = arming.pendingIdentifiers()
        // Only this namespace's identifiers are ours to retire.
        for identifier in pending where identifier.hasPrefix("tom.") && desired[identifier] == nil {
            arming.cancel(identifier: identifier)
        }
        // Armed unconditionally: `arm` replaces by identifier, so a live one
        // is re-armed in place — the same request, exactly one per event —
        // and a moved 1:1 rings at its new time instead of ringing stale.
        for (identifier, spec) in desired {
            arming.arm(
                identifier: identifier,
                fireDate: spec.fireDate,
                title: spec.title,
                body: spec.body
            )
        }
    }

    /// The alert's body: the local short time of the start — the one number
    /// a person scanning a banner needs.
    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    private static func shortTime(_ date: Date) -> String {
        shortTimeFormatter.string(from: date)
    }
}
