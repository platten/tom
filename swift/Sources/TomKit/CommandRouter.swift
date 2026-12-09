import Foundation
import Observation

// One command declaration feeding every door: a command declared once, with
// every key-and-menu reading taking it from the same declaration ("writing
// them out twice is how a menu ends up lying about the keys it answers"), a
// claim stack where the last claim answers, idempotent release, and `invoke`
// that ignores availability. Nothing here forwards keystrokes: AppKit's
// `.commands` modifier reads this declaration directly, and a native app's
// text editing reaches real responders without anyone forwarding ⌘X, ⌘C,
// ⌘V, ⌘A or ⌘Z.

/// A command the user can reach from the menu bar or the keyboard, in the order
/// the menus show them.
public enum TomCommand: String, CaseIterable, Sendable {
    case addPerson
    case exportBackup
    case exportMeetings
    case restoreBackup
    // No key, deliberately. ⌘Z belongs to the text field being edited — this
    // replaces the whole database, which is not what a person expects a key they
    // may have pressed in a text box to do — and it is offered greyed out when
    // there is nothing to undo rather than bound to a letter nobody would guess.
    case undoRestore
    case search
    case calendarFeeds
    case refreshFeeds
    // No key, deliberately — like undoRestore: the letter nobody would guess
    // is worse than the absence, and the door is the menu and the status item.
    case schedule1on1

    /// As macOS writes it: an ellipsis on anything that asks a question first.
    public var label: String {
        switch self {
        case .addPerson: "New Person…"
        case .exportBackup: "Export Backup…"
        case .exportMeetings: "Export 1:1s…"
        case .restoreBackup: "Restore from Backup…"
        case .undoRestore: "Undo Last Restore"
        case .search: "Search…"
        case .calendarFeeds: "Calendar Feeds…"
        case .refreshFeeds: "Refresh Feeds Now"
        case .schedule1on1: "Schedule new 1:1"
        }
    }

    /// The menu's help text — what the command is for, not a restatement of its
    /// name, since that is the part a menu cannot show by other means.
    public var tooltip: String {
        switch self {
        case .addPerson: "Add someone to your reports"
        case .exportBackup: "Write everything to a JSON file you keep yourself"
        case .exportMeetings: "Write the 1:1s and their notes to an Excel workbook, one sheet per person"
        case .restoreBackup: "Replace every row with the contents of a JSON backup"
        case .undoRestore: "Put back what the last restore replaced"
        case .search: "Find people, meetings and items by text"
        case .calendarFeeds: "Sync the calendars your 1:1s come from"
        case .refreshFeeds:
            "Ask every URL feed for its calendar again, without waiting for the schedule"
        case .schedule1on1: "Put a 1:1 on the calendar"
        }
    }

    /// The letter this command answers, or nil for a keyless one. Always with
    /// ⌘, and with ⌘⇧ when `shift` says so.
    public var key: String? {
        switch self {
        case .addPerson: "N"
        case .exportBackup: "E"
        case .exportMeetings: "E"
        case .restoreBackup: "O"
        case .undoRestore: nil
        case .search: "F"
        case .calendarFeeds: "F"
        case .refreshFeeds: "R"
        case .schedule1on1: nil
        }
    }

    public var shift: Bool { self == .calendarFeeds || self == .exportMeetings }

    /// The one declaration both halves use, in the shape a menu prints it: the
    /// serialized chord (an unmodified letter, or `⇧`-prefixed), or nil for the
    /// keyless command.
    public var chord: String? {
        guard let key else { return nil }
        return shift ? "⇧\(key)" : key
    }

    /// The chords macOS hands to nobody but the system — the Edit menu's text
    /// keys (⌘X, ⌘C, ⌘V, ⌘A, ⌘Z, ⌘⇧Z, which belong to the field being edited)
    /// and the app and window keys (⌘M, ⌘⇧M, ⌘H, ⌘Q, ⌘W). The letters TOM claims
    /// (N, E, ⇧E, O, F, ⇧F, R) are deliberately ones macOS leaves to the application;
    /// the disjointness of the two sets is a test, because a collision here is
    /// a menu item that silently never fires.
    public static let reservedMacChords: Set<String> = [
        "X", "C", "V", "A", "Z", "⇧Z", "M", "⇧M", "H", "Q", "W",
    ]
}

/// What a claimant offers for one command: run it as that screen would.
public typealias TomHandler = @MainActor @Sendable () async -> Void

/// Who answers each command right now, and whether the app can honour it at
/// all. Menus are not widgets: the menu bar is one description handed over
/// whenever it changes, so a view cannot own its items the way it owns its
/// buttons. This is what that description is built from, and the place a view
/// says *this one is mine* — see `claim`.
///
/// The router lives as long as the application (the old scope's "never
/// disposed" rule): disposing one would leave every menu item dead.
@Observable
@MainActor
public final class CommandRouter: @unchecked Sendable {
    /// Claims in the order they were taken: the last holder of a command
    /// answers it, so that ⌘F on the search view puts the caret back in its own
    /// field instead of opening a second search on top of the first. Not
    /// observable — a claim changing what it holds never redraws anything by
    /// itself; only `invoke` reads the stack.
    @ObservationIgnored private var claims: [TomClaim] = []

    /// Commands the app knows it cannot honour right now, greyed out in the
    /// menu. Observable because the menu's enabled states *are* its content
    /// between two redraws.
    private var unavailable: Set<TomCommand> = []

    public init() {}

    /// Takes over `handlers` for as long as the returned claim is held — which
    /// the view that claimed them releases when it goes away, exactly as it
    /// releases a listener.
    public func claim(_ handlers: [TomCommand: TomHandler]) -> TomClaim {
        let claim = TomClaim(router: self, handlers: handlers)
        claims.append(claim)
        return claim
    }

    /// Removes by identity, never "the last one": whoever releases is removed,
    /// and the order of the rest is untouched.
    func unclaim(_ claim: TomClaim) {
        claims.removeAll { $0 === claim }
    }

    /// Greyed out in the menu while false.
    ///
    /// Kept for the one command that can be unavailable *for a reason the app
    /// knows*: with no copy beside the database there is nothing to undo.
    /// Everything else that cannot run says so when it is reached — a feed pass
    /// already in flight, or no URL feed stored, is true for a moment and false
    /// the next, and a handler that explains beats a greyed item that guesses.
    ///
    /// Writes only on change, so a menu is never told something differed when
    /// nothing differed.
    public func setAvailable(_ command: TomCommand, _ available: Bool) {
        guard available != !unavailable.contains(command) else { return }
        if available {
            unavailable.remove(command)
        } else {
            unavailable.insert(command)
        }
    }

    public func available(_ command: TomCommand) -> Bool {
        !unavailable.contains(command)
    }

    /// Runs the command, as whoever is showing the screen would do it.
    ///
    /// Unavailability is deliberately *not* checked here: a key binding cannot
    /// be greyed out, and a command with nothing to act on has a handler that
    /// says so — which is also the only honest answer when the file behind
    /// "Undo Last Restore" was deleted by hand between the menu being drawn and
    /// the click. A command nobody claimed (a view-only test with no command
    /// layer above it) has nothing to run, and is not an error.
    public func invoke(_ command: TomCommand) async {
        guard let handler = claims.last(where: { $0.held && $0.handlers[command] != nil })?
            .handlers[command]
        else { return }
        await handler()
    }
}

/// A held `CommandRouter.claim`: hand the commands back when the view that
/// claimed them goes away.
@MainActor
public final class TomClaim {
    // Weak so the router, which lives forever, is not the thing keeping a
    // left-behind view's captured state alive through its handlers; the claim
    // itself is the only strong link either way.
    private weak var router: CommandRouter?
    let handlers: [TomCommand: TomHandler]
    var held = true

    init(router: CommandRouter, handlers: [TomCommand: TomHandler]) {
        self.router = router
        self.handlers = handlers
    }

    /// Idempotent, so a teardown that runs twice cannot pop the claim of the
    /// view underneath instead.
    public func release() {
        guard held else { return }
        held = false
        router?.unclaim(self)
        router = nil
    }
}
