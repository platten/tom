import XCTest

@testable import TomKit
@testable import TomKitUI

/// The rules the whole-branch review pulled out of `EditEventSheet` so they
/// could be pinned at all: which person id seeds the picker, and what an end
/// actually composes to. Both live as statics on the sheet for exactly this
/// reason — the sheets themselves need XCUITest to move, and these two facts
/// are arithmetic, not pixels.
@MainActor
final class CalendarSheetRulesTests: XCTestCase {
    /// A local instant from plain parts — the sheets compose through
    /// `Calendar.current`, so the tests state moments on the same clock.
    private func local(
        year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return Calendar.current.date(from: components)!
    }

    // MARK: Fix C — the composed end

    func testAnUntouchedSaveOfAPastMidnightEventKeepsTheStoredEndExactly() {
        // The reviewed defect: an event stored 23:30 → 00:30-next-day reads
        // its end picker as "00:30", and composing that back onto the start's
        // day lands 23 hours *behind* the instant it replaces — in the
        // override columns, where no re-sync can repair it. The composed end
        // must roll forward a day so an untouched save is the identity.
        let day = local(year: 2027, month: 6, day: 10)
        let storedStart = local(year: 2027, month: 6, day: 10, hour: 23, minute: 30)
        let storedEnd = local(year: 2027, month: 6, day: 11, hour: 0, minute: 30)
        XCTAssertEqual(
            EditEventSheet.composedEnd(day: day, start: storedStart, end: storedEnd),
            storedEnd
        )
    }

    func testAnEndLaterOnTheSameDayIsLeftWhereItWasComposed() {
        // The roll is for the past-midnight case only — a ordinary 09:00 →
        // 10:00 event must not grow a day on an untouched save.
        let day = local(year: 2027, month: 6, day: 10)
        let start = local(year: 2027, month: 6, day: 10, hour: 9, minute: 0)
        let end = local(year: 2027, month: 6, day: 10, hour: 10, minute: 0)
        XCTAssertEqual(EditEventSheet.composedEnd(day: day, start: start, end: end), end)
    }

    func testAnEndEqualingTheStartStaysEqualRatherThanRollingForward() {
        // An event stored with end == start (a feed may say so) must survive
        // an untouched save unchanged — the roll answers "end before start",
        // not "end at start".
        let day = local(year: 2027, month: 6, day: 10)
        let moment = local(year: 2027, month: 6, day: 10, hour: 23, minute: 30)
        XCTAssertEqual(EditEventSheet.composedEnd(day: day, start: moment, end: moment), moment)
    }

    // MARK: Fix B — the prefilled person

    private func person(id: Int64, cadence: Cadence = .none, name: String = "Ada") -> Person {
        let now = local(year: 2026, month: 1, day: 1)
        return Person(
            id: id, name: name, email: nil, team: nil,
            cadence: cadence, cadenceAnchor: nil, colorSeed: 1,
            notes: "", isArchived: false, createdAt: now, updatedAt: now
        )
    }

    func testThePickerSeedsTheEventsPersonOnlyWhenItCanOfferThatPerson() {
        let ada = person(id: 3)
        XCTAssertEqual(
            EditEventSheet.prefilledPerson(eventPersonId: 3, offering: [ada]), 3
        )
    }

    func testThePickerSeedsNothingForASavedPersonItCannotOffer() {
        // The reviewed defect: the sheet seeded its selection with the raw
        // stored id, and an archived (or deleted) person is not in the
        // screen's active list — the picker rendered an empty selection,
        // "Add a person first." never appeared, Save stayed enabled, and the
        // edit rewrote the same invisible id. An id the picker cannot show is
        // no selection: nil, which is what arms the gate and disables Save.
        XCTAssertEqual(
            EditEventSheet.prefilledPerson(eventPersonId: 9, offering: [person(id: 3)]),
            nil
        )
        XCTAssertEqual(
            EditEventSheet.prefilledPerson(eventPersonId: nil, offering: [person(id: 3)]),
            nil
        )
    }

    // MARK: The add sheet's Repeats prefill

    /// The picker greets the sheet with the person's own cadence: a weekly
    /// person's add sheet opens ready to make the next one recurring, a
    /// cadence-less person's opens on Never, and a sheet with no person at
    /// all cannot offer a series either.
    func testPrefilledRepeatsFollowThePersonsCadence() {
        XCTAssertEqual(
            AddEventSheet.prefilledRepeats(for: person(id: 1, cadence: .weekly)),
            .weekly
        )
        XCTAssertEqual(
            AddEventSheet.prefilledRepeats(for: person(id: 2, cadence: .monthly)),
            .monthly
        )
        XCTAssertEqual(
            AddEventSheet.prefilledRepeats(for: person(id: 3, cadence: .none)),
            .none
        )
        XCTAssertEqual(AddEventSheet.prefilledRepeats(for: nil), .none)
    }
}
