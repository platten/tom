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

    func testPolishPromptContainsOnlyOptedInFieldsAndTheirSavedLabels() throws {
        let sections = RecapSections(fields: [
            MeetingField(key: "decisions", label: "Decisions", email: true, value: "ship"),
            MeetingField(key: "roses", label: "Private Wins", email: false, value: "secret"),
            MeetingField(key: "follow_up", label: "Follow-up", email: true, value: "call"),
        ])
        let prompt = try SystemNotesPolisher.makePrompt(sections)
        XCTAssertTrue(prompt.contains("Decisions"))
        XCTAssertTrue(prompt.contains("Follow-up"))
        XCTAssertFalse(prompt.contains("Private Wins"))
        XCTAssertFalse(prompt.contains("secret"))
    }

    // MARK: The omission rule (the final review's finding 1)

    func testACleanedAnswerThatDropsAFilledSectionIsRejected() {
        // A validly decoded response can still drop a section: an empty or
        // whitespace-only array maps to "", and the sheet would silently
        // erase the section from the draft. No model needed — the rule is a
        // value check on the seam's currency.
        let source = RecapSections(roses: "- a", thorns: "- b", helpNeeded: "- c")
        // Partial omission: Thorns came back blank while the writer filled it.
        XCTAssertFalse(SystemNotesPolisher.cleanedKeepsEveryFilledSection(
            source: source,
            cleaned: RecapSections(roses: "a", thorns: "", helpNeeded: "c")))
        // Total omission: the whole email blanked — every section lost.
        XCTAssertFalse(SystemNotesPolisher.cleanedKeepsEveryFilledSection(
            source: source,
            cleaned: RecapSections(roses: "", thorns: "  ", helpNeeded: "\n")))
        // Every filled section kept: the answer stands.
        XCTAssertTrue(SystemNotesPolisher.cleanedKeepsEveryFilledSection(
            source: source,
            cleaned: RecapSections(roses: "a", thorns: "b", helpNeeded: "c")))
    }

    func testABlankSourceSectionMayComeBackBlank() {
        // Omission is only a loss where the writer had words: a section the
        // source left blank may stay blank, and the kept sections ride.
        let source = RecapSections(roses: "- a", thorns: "  ", helpNeeded: "")
        XCTAssertTrue(SystemNotesPolisher.cleanedKeepsEveryFilledSection(
            source: source,
            cleaned: RecapSections(roses: "a", thorns: "", helpNeeded: "")))
        // …while a blank source section that the model *filled* is no loss
        // either — the rule only guards the filled ones.
        XCTAssertTrue(SystemNotesPolisher.cleanedKeepsEveryFilledSection(
            source: source,
            cleaned: RecapSections(roses: "a", thorns: "b", helpNeeded: "c")))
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
