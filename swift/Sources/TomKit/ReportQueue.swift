import Foundation
import Observation

/// One transient report to the user. The id is what makes it dismissible:
/// the same words twice are two separate reports (back-to-back operations
/// both report), and a dismissal has to say *that one*, not *that sentence*.
public struct Report: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    /// Whether this sentence is a PROBLEM — the red end of Dart's two
    /// snackbars (`showProblem`/`showError` in red, `_report` in grey,
    /// `common.dart:44–52`). Colour is invisible to accessibility, so the
    /// kind travels with the sentence instead of living in a second queue:
    /// the banner view reads it, the unit tests pin it. Ordinary is the
    /// default because most sentences are ordinary.
    public let problem: Bool

    public init(text: String, problem: Bool = false) {
        self.id = UUID()
        self.text = text
        self.problem = problem
    }
}

/// The stack of reports the views show. The design's ruling for this area
/// was the Dart's — "transient reports keep the queue": "brief messages
/// stack and appear in order, so back-to-back operations both report" — and
/// that sentence is the whole specification of this class: `publish` appends
/// under whatever is still visible and never replaces it, and `dismiss`
/// drops exactly the one report it names.
///
/// Nothing here decides how long anything stays. Dart's snackbars timed
/// themselves out on the messenger's fixed four-second duration; here that
/// choice belongs to whoever draws the stack (the banner view, Task 8), so
/// the queue keeps one job — order — and an order is testable without
/// anybody owning a clock.
///
/// `@unchecked Sendable` records the same discipline as the router and the
/// refresher beside it: main-actor isolation makes every access serialized,
/// and the mark is what lets the rest of the app hold this without the
/// ceremony.
@Observable
@MainActor
public final class ReportQueue: @unchecked Sendable {
    /// What is on screen, oldest first. The queue stores the stacking order
    /// rather than a view reversing it: the spec's "appear in order" is a
    /// property of the reports, not of any one widget that might show them.
    public private(set) var visible: [Report] = []

    public init() {}

    /// Puts a report at the end of the stack, leaving everything earlier
    /// standing.
    public func publish(_ report: Report) {
        visible.append(report)
    }

    /// Takes one report out; the stack closes over it. An unknown id is a
    /// no-op, because a view's snapshot of the queue can be a beat stale by
    /// the time a click arrives, and that race must be harmless rather than
    /// fatal.
    public func dismiss(id: UUID) {
        visible.removeAll { $0.id == id }
    }
}
