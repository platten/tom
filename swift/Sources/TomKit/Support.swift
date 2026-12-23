import Foundation

// The user-visible sentences here are tested prose: asserted byte-for-byte,
// and unchanged across the product's whole history — nothing to "improve".

/// File-backed Nitrite store at `~/.tom/nitrite`, or in-memory when there is
/// no home directory.
///
/// A sandboxed app is given the container directory as its `HOME`, so inside
/// the sandbox this lands exactly at the path the README documents
/// (`…/Containers/com.platen.tom/Data/.tom/nitrite`), and outside it at the
/// plain home directory. Deliberately without a test of its own: it would create files
/// under the real `~/.tom`, which no test is allowed to touch; the opening
/// itself (`Bridge.open`) is tested through in-memory handles. The `home:` seam
/// below exists precisely so tests *can* be file-backed without touching the
/// real home — and `TestHooks.dbDirectory` lets a launched app (a XCUITest's
/// TOM) be file-backed in scratch space without any test mutating `HOME`.
public func openDefaultTom(bridge: Bridge) throws -> TomService {
    let home = ProcessInfo.processInfo.environment["HOME"]
        ?? ProcessInfo.processInfo.environment["USERPROFILE"]
    return try openDefaultTom(bridge: bridge, home: home)
}

/// The seam underneath: the directory rule made explicit, so a test hands in a
/// temp home (or none, for the in-memory case) instead of mutating the
/// environment. The debug hook directory outranks `home` when it is set.
public func openDefaultTom(bridge: Bridge, home: String?) throws -> TomService {
    #if DEBUG
    if let hook = TestHooks.dbDirectory {
        return try openTom(bridge: bridge, directory: URL(fileURLWithPath: hook, isDirectory: true))
    }
    #endif
    guard let home else {
        return try TomService(bridge: bridge, handle: bridge.open(path: nil))
    }
    return try openTom(
        bridge: bridge,
        directory: URL(fileURLWithPath: home).appendingPathComponent(".tom", isDirectory: true)
    )
}

/// Creates the directory if needed and opens the Nitrite (Fjall) store inside
/// it. The store is a *directory* named `nitrite`, not the legacy `tom.db`
/// file: Fjall is an LSM tree, and keeping it out of the old file's path
/// leaves that file untouched for the one-time legacy import to read. The core
/// looks for `schema.json` beside the store, in this directory.
private func openTom(bridge: Bridge, directory: URL) throws -> TomService {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = directory.appendingPathComponent("nitrite", isDirectory: true).path
    return try TomService(bridge: bridge, handle: bridge.open(path: store))
}

/// Open a service on a store directory directly — recovery doors, which
/// already know the store path and must open it after recovery/initialization.
public func openTomStore(bridge: Bridge, storeDirectory: URL) throws -> TomService {
    try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
    return try TomService(bridge: bridge, handle: bridge.open(path: storeDirectory.path))
}

/// Open an in-memory service — recovery doors use it only to reach the
/// recovery wire methods on a probe, never to read user data.
public func openInMemoryTom(bridge: Bridge) throws -> TomService {
    try TomService(bridge: bridge, handle: bridge.open(path: nil))
}

/// Today as a calendar day, in UTC — the day `due_report` is asked about; a
/// `CalendarDay` states that without pretending to be an instant.
public func utcToday() -> CalendarDay {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let parts = calendar.dateComponents([.year, .month, .day], from: Date())
    // Every `Date` names a real UTC Gregorian day, so the day it names is a
    // valid `CalendarDay`; these unwraps cannot fire.
    return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
}

/// `2026-11-09`, in local time — the year unpadded, month and day padded, as
/// users have always seen it.
public func ymd(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%d-%02d-%02d", parts.year!, parts.month!, parts.day!)
}

/// `2026-11-09 14:05`, in local time.
public func ymdHm(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(
        format: "%d-%02d-%02d %02d:%02d",
        parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!
    )
}

/// `20261110-173005`, read in the given zone (the machine's own by default) —
/// the save panel's filename stamp. Sortable as a string the way it sorts as
/// time, and filename-safe (no spaces, no colons); the year is padded to four
/// digits, unlike `ymd`'s unpadded `%d`, precisely so that string sort holds.
/// Deliberately not `backupStamp`: that one quotes a *file's* claimed export
/// time for display, this one writes the wall clock into a name.
public func fileStamp(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second], from: date
    )
    return String(
        format: "%04d%02d%02d-%02d%02d%02d",
        parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!
    )
}

/// The name the save panel proposes for an export: `tom-backup-` plus the
/// local stamp plus `.json` — deliberately local time, deliberately sortable
/// as a string.
public func exportSuggestedName(at date: Date = Date(), timeZone: TimeZone = .current) -> String {
    "tom-backup-\(fileStamp(date, timeZone: timeZone)).json"
}

/// The Excel export's sibling of the backup's: `tom-one-on-ones-` plus the
/// same local stamp, so a same-day re-export cannot propose a name an earlier
/// one already used.
public func meetingsExportSuggestedName(at date: Date = Date(), timeZone: TimeZone = .current) -> String {
    "tom-one-on-ones-\(fileStamp(date, timeZone: timeZone)).xlsx"
}

public func cadenceLabel(_ cadence: Cadence) -> String {
    switch cadence {
    case .none: "no cadence"
    case .weekly: "weekly"
    case .biweekly: "biweekly"
    case .monthly: "monthly"
    }
}

/// "2 people · 1 meeting · 3 items · 1 feed · 1 event", skipping empty tables.
public func countsSummary(_ counts: TableCounts) -> String {
    let parts: [(Int64, String, String)] = [
        (counts.people, "person", "people"),
        (counts.meetings, "meeting", "meetings"),
        (counts.actionItems, "item", "items"),
        (counts.calendarFeeds, "feed", "feeds"),
        (counts.calendarEvents, "event", "events"),
    ]
    let nonEmpty = parts.filter { $0.0 > 0 }.map { count in
        "\(count.0) \(count.0 == 1 ? count.1 : count.2)"
    }
    return nonEmpty.isEmpty ? "nothing" : nonEmpty.joined(separator: " · ")
}

/// "Restored 2 people · 1 meeting · copy saved to …" — the counts the
/// confirmation promised, then where the replaced state went. The copy is the
/// reason there is a way back, so naming it is the point; an in-memory database
/// cannot write one, and the sentence stays short.
public func restoredLine(what: String, counts: TableCounts, backupPath: String?) -> String {
    let way = backupPath.map { " · copy saved to \($0)" } ?? ""
    return "\(what) \(countsSummary(counts))\(way)"
}

/// The file's own stamp, in local time; nil says the file carried none rather
/// than inventing a date. Anything unparseable is shown as written, since it is
/// the file's claim, not ours — `TomTimestamp.parse` is deliberately strict
/// here: a hand-edited backup's odd stamp (a bare date, an offset) is quoted
/// verbatim rather than shown as a time we guessed at.
public func backupStamp(_ exportedAt: String?) -> String {
    guard let exportedAt else { return "no timestamp in the file" }
    guard let date = TomTimestamp.parse(exportedAt) else { return exportedAt }
    return ymdHm(date)
}
