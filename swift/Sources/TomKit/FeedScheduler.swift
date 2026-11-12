import Foundation

// The schedule `FeedRefresher` arms lives behind this seam so a test can speak
// of tomorrow: the old implementation armed plain `Timer`s on a wall clock no test
// could move, and this port must be able to hand the refresher a fake whose
// actions fire when the test says, and an injected instant to stamp with.

/// Ends one scheduled thing, permanently — after `cancel` its action may never
/// run again, even under `cancelAll`'s scheduler.
public protocol FeedScheduleCancellation: Sendable {
    func cancel()
}

/// Who decides *when* a refresh action runs. `FeedRefresher` arms its startup
/// and period passes through this; production gets `SystemFeedScheduler`, and a
/// test gets a fake that records the `(interval, repeats)` pair and lets the
/// test fire the action by hand.
public protocol FeedScheduling: Sendable {
    /// Runs `action` after `interval` seconds — once, or every `interval`
    /// until its cancellation is cancelled. The action arrives on the main
    /// actor; schedulers own that hop.
    func schedule(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @Sendable () -> Void
    ) -> any FeedScheduleCancellation

    /// Retires everything this scheduler was ever asked for and has not
    /// retired yet.
    func cancelAll()
}

/// The production scheduler: Foundation `Timer`s on the main run loop, one-for-one
/// the successors of the `Timer.scheduledTimer` pair the old port armed — same
/// default run-loop mode, so a held-open menu silences feed ticks exactly as it
/// did there, and the refresher's own `[weak self]` capture is what keeps a
/// forgotten timer from keeping the refresher alive.
public struct SystemFeedScheduler: FeedScheduling {
    /// Every timer still owed its cancellation. Strongly held until cancelled,
    /// deliberately: a run loop keeps only weak references to its timers, so a
    /// weak registry would leak live timers nobody can retire. (The brief's
    /// "weakly held" is honored where it bites — the action closure's capture
    /// of the refresher is weak, exactly as the old timer blocks captured
    /// `[weak self]`.)
    private final class Registry: @unchecked Sendable {
        // Every access under `lock`; the timers themselves are touched only on
        // the main queue.
        private let lock = NSLock()
        private var live: [Held] = []

        func add(_ held: Held) {
            lock.withLock { live.append(held) }
        }

        func remove(_ held: Held) {
            lock.withLock {
                if let index = live.firstIndex(where: { $0 === held }) {
                    live.remove(at: index)
                }
            }
        }

        func snapshot() -> [Held] {
            lock.withLock { live }
        }
    }

    /// One handed-out cancellation: the timer it owns exists only on the main
    /// queue, and `spent` means "install it dead" — the race where a caller
    /// cancels before the queue has even created the timer is answered by the
    /// install, not by a lock on creation.
    private final class Held: FeedScheduleCancellation, @unchecked Sendable {
        // Main-queue-only access to both; `nonisolated(unsafe)` records that
        // discipline across the hop (the same spelling `FeedRefresher` uses
        // for its timer plumbing, for the same reason).
        nonisolated(unsafe) var timer: Timer?
        nonisolated(unsafe) var spent = false
        private let registry: Registry

        init(registry: Registry) {
            self.registry = registry
            registry.add(self)
        }

        /// Called on the main queue only.
        func install(_ new: Timer) {
            if spent {
                new.invalidate()
                return
            }
            timer = new
            RunLoop.main.add(new, forMode: .default)
        }

        public func cancel() {
            registry.remove(self)
            if Thread.isMainThread {
                retire()
            } else {
                DispatchQueue.main.async { self.retire() }
            }
        }

        /// Main queue.
        private func retire() {
            spent = true
            timer?.invalidate()
            timer = nil
        }
    }

    private let registry: Registry

    public init() {
        registry = Registry()
    }

    public func schedule(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @Sendable () -> Void
    ) -> any FeedScheduleCancellation {
        let held = Held(registry: registry)
        DispatchQueue.main.async {
            let registry = self.registry
            let timer = Timer(timeInterval: interval, repeats: repeats) { _ in
                if !repeats {
                    // Spent: no cancellation can meaningfully retire it, and a
                    // one-shot should not linger in the registry.
                    registry.remove(held)
                }
                Task { @MainActor in action() }
            }
            held.install(timer)
        }
        return held
    }

    public func cancelAll() {
        for held in registry.snapshot() {
            held.cancel()
        }
    }
}
