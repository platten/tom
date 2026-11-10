import Foundation

/// The app's sections, in the order the sidebar shows them: what is due
/// today, the people behind those, the calendars they came from, and text
/// search across everything. This is what `AppModel.selection` holds —
/// the value a screen checks to know whether it is on screen, and the
/// destination a command deep-links into (a feed-problem card selects
/// `.feeds`; the commands select where their screens live).
///
/// String raw values because naming a section from outside a launch — a
/// URL, a test's identifier, a restored state — reads better as a word than
/// as an ordinal a future sidebar row would silently shift.
public enum TomSection: String, CaseIterable, Identifiable, Sendable {
    case due
    case people
    case feeds
    case search

    /// Spelled out because the standard library gives no enum an `id` for
    /// free, however well a raw value wants to be one.
    public var id: String { rawValue }
}
