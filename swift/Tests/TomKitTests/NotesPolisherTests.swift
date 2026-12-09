import Foundation
import XCTest

@testable import TomKit

/// The polisher seam's contract (spec §2): the mock carries the whole
/// contract so no test ever touches the model, the real polisher constructs
/// inertly and answers one of the four availability cases, and the
/// degradation sentences are pinned bytes like every other user-visible
/// sentence in the kit.
final class NotesPolisherTests: XCTestCase {
    // MARK: The mock

    func testTheMockReturnsItsFixedResponse() async throws {
        let mock = MockNotesPolisher(response: RecapSections(roses: "clean", thorns: "", helpNeeded: ""))
        let out = try await mock.polish(RecapSections(roses: "raw", thorns: "raw", helpNeeded: "raw"))
        XCTAssertEqual(out, RecapSections(roses: "clean", thorns: "", helpNeeded: ""))
    }

    func testTheMockThrowsItsError() async {
        let empty = RecapSections(roses: "", thorns: "", helpNeeded: "")
        for expected in [NotesPolishError.rateLimited, .failed] {
            let mock = MockNotesPolisher(error: expected)
            do {
                _ = try await mock.polish(empty)
                XCTFail("the mock swallowed \(expected)")
            } catch let error as NotesPolishError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testTheDelayedMockDelays() async throws {
        let mock = MockNotesPolisher(response: RecapSections(roses: "x", thorns: "", helpNeeded: ""),
                                     delay: .milliseconds(60))
        let start = Date()
        _ = try await mock.polish(RecapSections(roses: "", thorns: "", helpNeeded: ""))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.05)
    }

    // MARK: The real one

    func testTheSystemPolisherConstructsInertlyAndAnswersAnAvailabilityCase() {
        // SystemNotesPolisher() must not trap; availability is one of the four.
        let polisher = SystemNotesPolisher()
        let availability = polisher.availability
        let known: [NotesPolishAvailability] = [
            .available, .deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady,
        ]
        XCTAssertTrue(known.contains(availability), "unexpected availability: \(availability)")
    }

    // MARK: The sentences

    func testTheSentencesAreThePinnedBytes() {
        XCTAssertEqual(notesPolishUnavailableSentence(.appleIntelligenceNotEnabled),
                       "Turn on Apple Intelligence in System Settings to clean up the wording.")
        XCTAssertEqual(notesPolishUnavailableSentence(.modelNotReady),
                       "The model isn't ready yet — try again in a moment.")
        XCTAssertNil(notesPolishUnavailableSentence(.deviceNotEligible))
        XCTAssertNil(notesPolishUnavailableSentence(.available))
        XCTAssertEqual(notesPolishFailureSentence(.rateLimited),
                       "The model is busy — your draft is untouched; try again later.")
        XCTAssertEqual(notesPolishFailureSentence(.failed),
                       "Wording cleanup failed — your draft is untouched.")
    }
}
