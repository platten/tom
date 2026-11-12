import XCTest

@testable import TomKit

// The stack of sentences the banners draw (Task 8), and the kind each one
// carries (Task 15). The old app had two snackbars — `_report` said ordinary things
// in grey and `showProblem`/`showError` said failures in red
// (the old shared helpers) — and that difference is invisible to accessibility
// and therefore invisible to the UI tests. The kind is pinned here, in the
// queue the view reads, while the flow tests pin the words.

@MainActor
final class ReportQueueTests: XCTestCase {
    /// The everyday sentence is ordinary-kind by default — every call site
    /// that does not name a problem keeps its grey banner without having to
    /// say so.
    func testAReportDefaultsToTheOrdinaryKind() {
        XCTAssertFalse(Report(text: "Added Bob").problem)
    }

    /// The kind rides the report through the queue: it survives publish and
    /// it survives a neighbour's dismissal, and the order underneath stays
    /// the publish order the design's ruling demands.
    func testProblemKindSurvivesPublishingAndNeighbourDismissal() {
        let queue = ReportQueue()
        let added = Report(text: "Added Bob")
        let failure = Report(
            text: "Work: feed https://x/a.ics responded with HTTP 500",
            problem: true
        )
        let counts = Report(text: "Home: 1 inserted, 0 updated")
        queue.publish(added)
        queue.publish(failure)
        queue.publish(counts)
        XCTAssertEqual(queue.visible.map(\.problem), [false, true, false])
        queue.dismiss(id: failure.id)
        XCTAssertEqual(
            queue.visible.map(\.text),
            ["Added Bob", "Home: 1 inserted, 0 updated"]
        )
        XCTAssertEqual(queue.visible.map(\.problem), [false, false])
    }

    /// The stack keeps its newest four, not everything it ever saw. Here
    /// dismissal belongs to the user (Task 15's ruling), so without a bound
    /// a long session buries the very content the reports were reporting on
    /// under a wall of stale confirmations — the old app's messenger expired old
    /// snackbars by itself, so its wall never grew, and this is the same
    /// bound taken without a clock: the oldest fall off when the newest
    /// arrives, order underneath stays the publish order the design's ruling
    /// demands, and the fewest stack any flow test ever asserts (two) sits
    /// well inside the cap.
    func testTheStackKeepsTheNewestReportsAndDropsTheOldest() {
        let queue = ReportQueue()
        for index in 1...6 {
            queue.publish(Report(text: "r\(index)"))
        }
        XCTAssertEqual(queue.visible.map(\.text), ["r3", "r4", "r5", "r6"])
        // Steady state: every further report pushes one more off the front.
        queue.publish(Report(text: "r7"))
        XCTAssertEqual(queue.visible.map(\.text), ["r4", "r5", "r6", "r7"])
    }
}
