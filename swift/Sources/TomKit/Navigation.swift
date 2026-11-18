import Foundation

/// The app's destinations: what is due today, the month those meetings land
/// in, the people behind them, the calendars they came from — the sidebar's
/// four rows, in its order — and
/// the search results, which have no row: the window toolbar's search field
/// selects them by being typed into, and ⌘F by being pressed. This is what `AppModel.selection` holds —
/// the value a screen checks to know whether it is on screen, and the
/// destination a command deep-links into (a feed-problem card selects
/// `.feeds`; the commands select where their screens live).
///
/// String raw values because naming a section from outside a launch — a
/// URL, a test's identifier, a restored state — reads better as a word than
/// as an ordinal a future sidebar row would silently shift.
public enum TomSection: String, CaseIterable, Identifiable, Sendable {
    case due
    case calendar
    case people
    case feeds
    case search

    /// Spelled out because the standard library gives no enum an `id` for
    /// free, however well a raw value wants to be one.
    public var id: String { rawValue }
}
