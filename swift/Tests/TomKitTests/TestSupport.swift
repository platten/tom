import Foundation
import XCTest

@testable import TomKit

// Shared plumbing for the TomKit tests. Nothing here touches the real `~/.tom`:
// every database is the in-memory one (`open(path: nil)`), and the fixture
// directory is read-only — the same files the Rust `dispatch_test` regenerates
// with `UPDATE_FIXTURES=1` are the ones decoded here.

enum TestSupport {
    /// Repo root, walked up from this file: `…/swift/Tests/TomKitTests/…` →
    /// three parents is `swift/`, one more is the checkout root.
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // TomKitTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // swift
        .deletingLastPathComponent() // repo root

    /// The golden wire fixtures — shared with the Rust side, never rewritten by
    /// a Swift test.
    static var fixturesDir: URL {
        repoRoot.appendingPathComponent("rust/bridge/tests/fixtures", isDirectory: true)
    }

    /// The cdylib under test, in the workspace target dir (the embed phase and
    /// `cargo build -p tom-bridge` both write there — see `Bridge.candidatePaths`).
    static var debugDylib: URL {
        repoRoot.appendingPathComponent("target/debug/libtom_bridge.dylib")
    }

    /// One fixture's bytes as a JSON `Envelope` payload container expects: the
    /// files are one line plus a trailing newline, and trailing whitespace is
    /// trimmed so a Swift-only change of heart can never appear as a "drift".
    static func fixtureData(_ name: String) throws -> Data {
        let url = fixturesDir
            .appendingPathComponent(name)
            .appendingPathExtension("json")
        let text = try String(contentsOf: url, encoding: .utf8)
        return Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }

    /// Decodes a fixture's `{"ok": …}` envelope to its payload. Fixtures never
    /// carry `{"ok": null}`, so a nil payload here is the fixture being wrong.
    static func decodeFixture<Result: Decodable>(
        _ name: String,
        as type: Result.Type
    ) throws -> Result {
        let envelope = try makeTomDecoder().decode(
            WireEnvelope<Result>.self,
            from: try fixtureData(name)
        )
        guard let value = envelope.ok else {
            throw TomError(message: "fixture \(name) carried a null payload")
        }
        return value
    }

    /// A live service on a fresh in-memory database — the same `Bridge` +
    /// `tom_open(NULL)` path the app uses, minus the file.
    static func makeInMemoryService() throws -> TomService {
        let bridge = try Bridge.load()
        return try TomService(bridge: bridge, handle: bridge.open(path: nil))
    }

    /// The same pair `makeInMemoryService` builds internally, handed out whole:
    /// whoever owns a service owns the `Bridge` it was opened through
    /// (`AppModel` takes both), and the service's own reference is
    /// deliberately private.
    static func makeInMemoryPair() throws -> (Bridge, TomService) {
        let bridge = try Bridge.load()
        return (bridge, try TomService(bridge: bridge, handle: bridge.open(path: nil)))
    }
}

extension XCTestCase {
    /// The dylib is built by cargo, not by `swift test`; skip (loudly, with the
    /// command that fixes it) rather than fail when it is simply not there yet.
    func skipUnlessBridgeBuilt() throws {
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: TestSupport.debugDylib.path),
            "libtom_bridge.dylib is not built — run `cargo build -p tom-bridge` first"
        )
    }
}

/// Runs `body` and returns the message of the `TomError` it threw, or nil if it
/// did not throw. Every bridge refusal's *text* is the assertion (the messages
/// are written to be shown, so their exact words are part of the contract).
func tomErrorMessage(_ body: () throws -> Void) -> String? {
    do {
        try body()
        return nil
    } catch let error as TomError {
        return error.message
    } catch {
        return "\(error)"
    }
}

/// A UTC instant from plain parts — tests state the moment they mean instead of
/// praying about the machine's zone.
func utcDate(
    year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    // Every triple here is a real day; a nil would be a broken test, not a
    // broken library.
    return calendar.date(from: components)!
}

/// The compact RFC 5545 UTC form (`20261109T143000Z`) that `ics.rs` parses.
func icsCompact(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    formatter.timeZone = TimeZone(identifier: "UTC")!
    return formatter.string(from: date)
}

/// One-VEVENT VCALENDAR document, CRLF-joined like a real feed.
func icsDoc(
    uid: String,
    summary: String,
    attendees: [String] = [],
    start: Date,
    end: Date? = nil
) -> String {
    var lines = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//TOM tests//EN",
        "BEGIN:VEVENT",
        "UID:\(uid)",
        "SUMMARY:\(summary)",
        "DTSTART:\(icsCompact(start))",
    ]
    if let end {
        lines.append("DTEND:\(icsCompact(end))")
    }
    for attendee in attendees {
        lines.append("ATTENDEE;CN=Test Person:mailto:\(attendee)")
    }
    lines.append("END:VEVENT")
    lines.append("END:VCALENDAR")
    return lines.joined(separator: "\r\n")
}

/// Runs `body` with `name` set to `value`, restoring whatever was there before
/// (including nothing) on the way out, so a hook never leaks into the next
/// test. Both spellings live here since Task 6 because two test files now
/// drive production code off the environment — `HooksTests` against the hooks
/// themselves, `AppModelTests` against the launch gate that reads them — and
/// an environment leaking between tests is a lying test.
func withEnv(_ name: String, _ value: String, _ body: () throws -> Void) throws {
    let previous = getenv(name).map { String(cString: $0) }
    setenv(name, value, 1)
    defer {
        if let previous {
            setenv(name, previous, 1)
        } else {
            unsetenv(name)
        }
    }
    try body()
}

/// The same seam for `await`ing bodies. The body crosses isolation, so it is
/// `sending`; the environment it mutates is process-global anyway.
func withEnv(
    _ name: String, _ value: String, _ body: sending () async throws -> Void
) async throws {
    let previous = getenv(name).map { String(cString: $0) }
    setenv(name, value, 1)
    defer {
        if let previous {
            setenv(name, previous, 1)
        } else {
            unsetenv(name)
        }
    }
    try await body()
}

/// A schedule the test drives by hand: every `schedule` is recorded, `fire`
/// runs a live action, `cancel` retires one for good — and nothing here waits
/// on a real clock. Promoted from `FeedRefresherTests` by Task 6, because
/// `AppModel` arms through the same seam: what the refresher was told to
/// schedule — and what `startSchedule` refused to schedule at all — is read
/// from one recorder either way.
/// `@unchecked Sendable` records the lock discipline: every field read or
/// write happens under `lock`.
final class FakeScheduler: FeedScheduling, @unchecked Sendable {
    private struct Entry {
        let interval: TimeInterval
        let repeats: Bool
        let action: @Sendable () -> Void
        var live = true
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func schedule(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @Sendable () -> Void
    ) -> any FeedScheduleCancellation {
        lock.lock()
        let index = entries.count
        entries.append(Entry(interval: interval, repeats: repeats, action: action))
        lock.unlock()
        return Cancellation(scheduler: self, index: index)
    }

    func cancelAll() {
        lock.lock()
        let live = entries.indices.filter { entries[$0].live }
        lock.unlock()
        for index in live { cancel(index) }
    }

    /// What the refresher armed, in order — intervals, once-vs-repeats, and
    /// whether each is still live.
    var scheduled: [(interval: TimeInterval, repeats: Bool, live: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map { ($0.interval, $0.repeats, $0.live) }
    }

    /// The test's "the timer went off": runs the `index`th schedule's action
    /// unless it has been cancelled.
    func fire(_ index: Int) {
        lock.lock()
        guard index < entries.count, entries[index].live else {
            lock.unlock()
            return
        }
        let action = entries[index].action
        lock.unlock()
        action()
    }

    private func cancel(_ index: Int) {
        lock.lock()
        entries[index].live = false
        lock.unlock()
    }

    private struct Cancellation: FeedScheduleCancellation {
        let scheduler: FakeScheduler
        let index: Int
        func cancel() { scheduler.cancel(index) }
    }
}

/// One sync a write door asked the Obsidian export for — the meeting's id
/// and, for an edit, the row as it stood before.
struct ObsidianSyncCall: Equatable {
    let id: Int64
    let previous: Meeting?
}

/// The Obsidian seam's fake: records what `recordMeeting` and `saveMeeting`
/// asked it to sync, and scripts the throw the failing-vault path rides.
/// `@unchecked Sendable` records the lock discipline: every field read or
/// write happens under `lock`.
final class FakeObsidianSync: ObsidianSyncing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ObsidianSyncCall] = []
    let thrown: Error?

    init(thrown: Error? = nil) {
        self.thrown = thrown
    }

    var synced: [ObsidianSyncCall] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func syncMeeting(id: Int64, previous: Meeting?) throws {
        if let thrown { throw thrown }
        lock.lock()
        defer { lock.unlock() }
        recorded.append(ObsidianSyncCall(id: id, previous: previous))
    }

    func syncAll() throws -> Int {
        if let thrown { throw thrown }
        return 0
    }
}
