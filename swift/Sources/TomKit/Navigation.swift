import Foundation

/// The app's destinations: what is due today, the items still open across
/// every 1:1, the month those meetings land in, the people behind them —
/// the sidebar's four rows, in its order — and the search results, which have
/// no row: the window toolbar's search field selects them by being typed
/// into, and ⌘F by being pressed. This is what `AppModel.selection` holds —
/// the value a screen checks to know whether it is on screen, and the
/// destination a command deep-links into.
///
/// String raw values because naming a section from outside a launch — a
/// URL, a test's identifier, a restored state — reads better as a word than
/// as an ordinal a future sidebar row would silently shift.
public enum TomSection: String, CaseIterable, Identifiable, Sendable {
    case due
    case items
    case calendar
    case people
    case search

    /// Spelled out because the standard library gives no enum an `id` for
    /// free, however well a raw value wants to be one.
    public var id: String { rawValue }
}

/// The Settings window's tabs: the app's preferences (the feed check
/// interval and the user's own email address, the recap's CC) and the feeds
/// screen — the feeds TOM keeps and what is upcoming from them, which lives
/// in Settings rather than the main window because it is a window-sized
/// list, not a screen the sidebar row points at. This is
/// what `AppModel.settingsTab` holds — the value the Settings window reads
/// to know which tab is showing, and the value the feeds doors (the View
/// menu's "Calendar Feeds…" and the feed-problem card) set before opening
/// the window.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case feeds

    public var id: String { rawValue }
}
