import SwiftUI
import TomKit

/// The local calendar day an event stands on — the unit the per-day doors
/// (cancel the day, move the occurrence) address it by, and the day the
/// skip and move services ask for.
extension CalendarEvent {
    var localDay: CalendarDay {
        CalendarDay(localDate: startAt)
    }
}

/// The calendar's two sheets: putting a 1:1 on the grid, and retimeing or
/// reassigning one already on it. Both share the shell every editing sheet
/// keeps — `FormSheet` body, Cancel and Save in the standard toolbar slots,
/// Escape out, Return through the save — and one rule above all of them:
/// **an event always has a person.** There is no way to run either save
/// without one chosen; the button is disabled and the screen says so, which
/// is the core's guarantee rendered as construction rather than as a refusal.
///
/// `AddEventSheet` opens from a day click (the walk's `add-today` stop is its
/// tested stand-in) prefilled for that day at 09:00 local with the first
/// active person already chosen — the fewest keystrokes from open to saved.
/// The summary is built from that person ("1:1 with Ada"), because the sheet
/// schedules *who*, and TOM's whole calendar is 1:1s. Its Repeats picker
/// opens on the person's own cadence: Never saves the one event, anything
/// else writes the person's series instead — the picked day becomes the
/// series' start and the picked hour its time. `EditEventSheet` opens
/// from a chip's popover through its Edit… door, prefilled from the event's
/// live row; its person picker is Review Focus 4's second door — an event
/// that matched nobody gains its person here exactly as the popover's assign
/// picker does, and re-assigning is one field change among the times.
///
/// Both saves follow the house order: call the service, re-read the
/// presenter, close. A throw publishes the core's own sentence and keeps the
/// sheet open to fix; a cancel makes no service call at all, so the grid
/// reload simply never happens — nothing was created, nothing changed.
///
/// One prefill rule belongs in writing: an event with no declared end shows
/// its end picker one hour after the start, because this wire can say "leave
/// the end as it stands" but never "clear the end" — saving such an edit
/// gives the event the end on screen. That is the sheet being honest about
/// what it shows rather than hiding a future it cannot remove.
///
/// Two seed-and-compose rules ride alongside, and `CalendarSheetRulesTests`
/// pins them: the edit sheet seeds its picker only with a person it can
/// actually offer (an archived person's raw id is no selection, and the
/// "Add a person first." gate must see that), and an end time composing
/// before the start rolls forward one day — an event stored across midnight
/// survives an untouched save with exactly the instants it had.
@MainActor
struct AddEventSheet: View {
    private let model: AppModel
    /// The people this sheet offers — the screen's active list, passed as a
    /// value so the sheet never re-reads under itself.
    private let people: [Person]
    private let created: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// The chosen person — seeded with the first active one, so a sheet that
    /// opens on a screen with people always opens saveable.
    @State private var personPick: Int64?
    @State private var date: Date
    /// Held as a full instant whose day part is ignored; the composed start
    /// reads its hour and minute from here. Seeded to 09:00 on the tapped day.
    @State private var time: Date
    /// What the save does: a single 1:1, or the person's whole series.
    /// Seeded from the person the sheet opens on — a cadenced person's add
    /// sheet opens ready to extend the series.
    @State private var repeats: Cadence
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the sheet claims above CalendarView and
    /// releases on dismiss, exactly as the feed sheet does.
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the three controls, then the sheet's
    /// Cancel and Save.
    private enum Stop: Hashable {
        case person, date, time, cancel, save
    }

    init(model: AppModel, day: Date, people: [Person], created: @escaping () -> Void) {
        self.model = model
        self.people = people
        self.created = created
        self.date = day
        self.time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        self._personPick = State(initialValue: people.first?.id)
        self._repeats = State(initialValue: Self.prefilledRepeats(for: people.first))
    }

    /// The picker's opening choice: the person the sheet opens on, in their
    /// own cadence — a weekly person's sheet opens on Weekly, so pressing
    /// straight through extends the series instead of shadowing it with a
    /// single event. No person, no series to offer.
    static func prefilledRepeats(for person: Person?) -> Cadence {
        person?.cadence ?? .none
    }

    var body: some View {
        FormSheet(title: "Add event") {
            Section {
                if people.isEmpty {
                    // Not a hidden condition: the reason Save is dead, said.
                    Text("Add a person first.")
                        .foregroundStyle(.secondary)
                }
                Picker("Person", selection: $personPick) {
                    Text("Choose…").tag(Optional<Int64>.none)
                    ForEach(people, id: \.id) { person in
                        Text(person.name).tag(Optional(person.id))
                    }
                }
                .accessibilityIdentifier(TomIdentifiers.eventPerson)
                .focusable()
                .focused($focused, equals: .person)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .accessibilityIdentifier(TomIdentifiers.eventDate)
                    .focusable()
                    .focused($focused, equals: .date)
                DatePicker("Start time", selection: $time, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier(TomIdentifiers.eventTime)
                    .focusable()
                    .focused($focused, equals: .time)
                // Not a walk stop, on the same ruling as the person picker:
                // the tests drive it by identifier, and no walk names it.
                Picker("Repeats", selection: $repeats) {
                    Text("Never").tag(Cadence.none)
                    Text("Weekly").tag(Cadence.weekly)
                    Text("Biweekly").tag(Cadence.biweekly)
                    Text("Monthly").tag(Cadence.monthly)
                }
                .accessibilityIdentifier(TomIdentifiers.eventRepeats)
            }
        } hidden: {
            #if DEBUG
            // CalendarView gates its own report while this sheet is up, so
            // only one report is ever visible.
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add event") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.addEventSave)
                .disabled(personPick == nil)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            focused = .person
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// Create on the local feed (the service picks the feed and uid), then
    /// the house order: re-read the grid, close. No announcement — a new chip
    /// on the day is the screen's own report of what happened. A throw keeps
    /// the sheet open with the core's sentence published.
    ///
    /// A Repeats choice above Never does not create an event: it writes the
    /// person's series — the picked day as its start, the picked hour as its
    /// time — and the picked day is the series' first occurrence, so the grid
    /// still gains exactly one chip for the action.
    private func save() {
        guard let personPick, let person = people.first(where: { $0.id == personPick }) else {
            return  // the disabled button is the only other door; both shut.
        }
        do {
            if repeats == .none {
                _ = try model.service.createEvent(
                    personId: personPick,
                    summary: "1:1 with \(person.name)",
                    startAt: Self.moment(day: date, time: time),
                    endAt: nil  // a hand-scheduled 1:1 with no declared end.
                )
            } else {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
                _ = try model.service.setPersonSeries(
                    personId: personPick,
                    cadence: repeats,
                    startDate: CalendarDay(localDate: date),
                    seriesTime: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
                )
            }
            created()
            dismiss()
        } catch {
            // A throw here is a problem, not an ordinary sentence.
            model.publishProblem("\(error)")
        }
    }

    /// The two pickers compose into one instant: the Date picker's local day
    /// with the time picker's hour and minute. Components, never an offset —
    /// a DST day gets exactly the wall-clock time it names. Shared with the
    /// edit sheet: both hold the same two pickers and must compose them the
    /// same way.
    fileprivate static func moment(day: Date, time: Date) -> Date {
        let calendar = Calendar.current
        let dayParts = calendar.dateComponents([.year, .month, .day], from: day)
        let timeParts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(
            from: DateComponents(
                year: dayParts.year, month: dayParts.month, day: dayParts.day,
                hour: timeParts.hour, minute: timeParts.minute
            )
        ) ?? day
    }

    #if DEBUG
    /// The five stops, in body order; static and never empty.
    private static let walkStops: [Stop] = [.person, .date, .time, .cancel, .save]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .person: TomIdentifiers.eventPerson
        case .date: TomIdentifiers.eventDate
        case .time: TomIdentifiers.eventTime
        case .cancel: "cancel"
        case .save: TomIdentifiers.addEventSave
        }
    }

    /// The stop's real action: controls take the caret, Cancel closes, and
    /// Save creates exactly what the sheet holds.
    private func activate(_ stop: Stop) {
        switch stop {
        case .person: focused = .person
        case .date: focused = .date
        case .time: focused = .time
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif
}

/// The edit sheet a chip's Edit… door opens: the event's person and local
/// times, prefilled from its live row, saved as one `edit_event` call. Every
/// provided field replaces; nothing on this form can clear a person (the
/// picker has no empty choice once the event has one) and nothing can clear
/// an end — see the file comment for what that costs a save. The grid reloads
/// only through this save, never through Cancel.
@MainActor
struct EditEventSheet: View {
    private let model: AppModel
    private let event: CalendarEvent
    private let people: [Person]
    private let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// Seeded with the event's own person — nil exactly when the event has
    /// none or its saved person is not on this screen's active list (see
    /// `prefilledPerson`), which is when Save stays shut until a name is
    /// chosen (Review Focus 4: even this door cannot save an ownerless
    /// event — nor one owned by a person it cannot show).
    @State private var personPick: Int64?
    @State private var date: Date
    @State private var start: Date
    @State private var end: Date
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    private enum Stop: Hashable {
        case person, date, start, end, cancel, save
    }

    init(model: AppModel, event: CalendarEvent, people: [Person], saved: @escaping () -> Void) {
        self.model = model
        self.event = event
        self.people = people
        self.saved = saved
        self.date = event.startAt
        self.start = event.startAt
        // No declared end reads here as one hour after the start: this wire
        // has no way to say "clear the end", so an event edited at all ends
        // up with the end this picker shows — said, not hidden.
        self.end = event.endAt ?? event.startAt.addingTimeInterval(3600)
        self._personPick = State(
            initialValue: Self.prefilledPerson(eventPersonId: event.personId, offering: people)
        )
    }

    /// The stored person id, kept only when `people` actually contains that
    /// person. Seeding the raw id otherwise was a reviewed defect: an
    /// archived or deleted person is not on the screen's active list, so the
    /// picker rendered an empty selection while `personPick` held a value —
    /// "Add a person first." never appeared, Save stayed enabled, and the
    /// save rewrote the same invisible id. An id the picker cannot show is
    /// no selection: nil, which arms the gate and disables Save.
    static func prefilledPerson(eventPersonId: Int64?, offering people: [Person]) -> Int64? {
        people.first { $0.id == eventPersonId }?.id
    }

    /// The end picker's time composed onto the edited day, rolled forward one
    /// day exactly when it would land before the composed start. An event
    /// stored across midnight (23:30 → 00:30 the next day) reads its end
    /// picker as the small wall-clock time, and composing that back onto the
    /// start's day parked it nearly a day behind the instant it replaced —
    /// written into the override columns, where no re-sync could repair it.
    /// With the roll an untouched save is the identity, and a moved end means
    /// what it says; an end equal to the start stays equal — a feed may
    /// declare a zero-length event, and that answer should survive the save.
    static func composedEnd(day: Date, start: Date, end: Date) -> Date {
        let composedStart = AddEventSheet.moment(day: day, time: start)
        let composedEnd = AddEventSheet.moment(day: day, time: end)
        guard composedEnd < composedStart else { return composedEnd }
        return Calendar.current.date(byAdding: .day, value: 1, to: composedEnd) ?? composedEnd
    }

    var body: some View {
        FormSheet(title: "Edit event") {
            Section {
                if personPick == nil {
                    Text("Add a person first.")
                        .foregroundStyle(.secondary)
                }
                Picker("Person", selection: $personPick) {
                    Text("Choose…").tag(Optional<Int64>.none)
                    ForEach(people, id: \.id) { person in
                        Text(person.name).tag(Optional(person.id))
                    }
                }
                .accessibilityIdentifier(TomIdentifiers.editEventPerson)
                .focusable()
                .focused($focused, equals: .person)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .accessibilityIdentifier(TomIdentifiers.editEventDate)
                    .focusable()
                    .focused($focused, equals: .date)
                DatePicker("Start time", selection: $start, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier(TomIdentifiers.editEventStart)
                    .focusable()
                    .focused($focused, equals: .start)
                DatePicker("End time", selection: $end, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier(TomIdentifiers.editEventEnd)
                    .focusable()
                    .focused($focused, equals: .end)
            }
        } hidden: {
            #if DEBUG
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.editEventSave)
                .disabled(personPick == nil)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            focused = .person
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// One call carries person and both composed times — times written here
    /// become overrides no feed fetch will snap back. Then the house order:
    /// re-read, close; a throw keeps the sheet open with the core's sentence.
    private func save() {
        do {
            _ = try model.service.editEvent(
                id: event.id,
                personId: personPick,
                startAt: AddEventSheet.moment(day: date, time: start),
                endAt: Self.composedEnd(day: date, start: start, end: end)
            )
            saved()
            dismiss()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    #if DEBUG
    private static let walkStops: [Stop] = [.person, .date, .start, .end, .cancel, .save]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .person: TomIdentifiers.editEventPerson
        case .date: TomIdentifiers.editEventDate
        case .start: TomIdentifiers.editEventStart
        case .end: TomIdentifiers.editEventEnd
        case .cancel: "cancel"
        case .save: TomIdentifiers.editEventSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .person: focused = .person
        case .date: focused = .date
        case .start: focused = .start
        case .end: focused = .end
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif
}

/// The move sheet a recurring chip's Move… door opens: one date picker,
/// prefilled to the day after the occurrence's own. Saving skips the old day
/// and stands a single hand-scheduled 1:1 in on the new one, at the series'
/// hour — the core's one-occurrence reschedule, whole. House order as always:
/// service, reload, close; a throw keeps the sheet open with the sentence.
@MainActor
struct MoveEventSheet: View {
    private let model: AppModel
    private let event: CalendarEvent
    private let people: [Person]
    private let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// The day the 1:1 moves to — the day after the one it leaves, because
    /// "move it" unqualified means "the next day".
    @State private var day: Date
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var walkedStop: Stop?
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    private enum Stop: Hashable {
        case date, cancel, save
    }

    init(model: AppModel, event: CalendarEvent, people: [Person], saved: @escaping () -> Void) {
        self.model = model
        self.event = event
        self.people = people
        self.saved = saved
        self.day = Self.movePrefill(event: event.localDay).localDate
    }

    /// The prefill: the day after the occurrence's own, by calendar
    /// arithmetic — a month edge rolls, a day offset never would.
    static func movePrefill(event day: CalendarDay) -> CalendarDay {
        CalendarDay(localDate: Calendar.current.date(byAdding: .day, value: 1, to: day.localDate)!)
    }

    var body: some View {
        FormSheet(title: "Move 1:1") {
            Section {
                DatePicker("Move to", selection: $day, displayedComponents: .date)
                    .accessibilityIdentifier(TomIdentifiers.moveEventDate)
                    .focusable()
                    .focused($focused, equals: .date)
            }
        } hidden: {
            #if DEBUG
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Move") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.moveEventSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            focused = .date
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    private func save() {
        guard let personId = event.personId else { return }
        do {
            _ = try model.service.moveOccurrence(
                personId: personId,
                fromDate: event.localDay,
                toDate: CalendarDay(localDate: day)
            )
            saved()
            dismiss()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    #if DEBUG
    private static let walkStops: [Stop] = [.date, .cancel, .save]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .date: TomIdentifiers.moveEventDate
        case .cancel: "cancel"
        case .save: TomIdentifiers.moveEventSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .date: focused = .date
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif
}

/// The series sheet a recurring chip's Edit series… door opens: the person's
/// whole cadence — the day it starts, the hour it runs, how often. Prefilled
/// from the stored person (the effective start, the stored hour or 09:00,
/// the stored cadence), saved as one `set_person_series` write. The cadence
/// picker has no "none" — this sheet edits a series that stands; taking one
/// down is the person form's door.
@MainActor
struct SeriesEditSheet: View {
    private let model: AppModel
    private let person: Person
    private let people: [Person]
    private let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var cadence: Cadence
    /// The series' start day — the anchor, full instant held for the picker.
    @State private var start: Date
    /// The series' hour, held as an instant whose day part is ignored.
    @State private var time: Date
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var walkedStop: Stop?
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The cadence picker is deliberately not a walk stop, on the pickers'
    /// long-standing ruling.
    private enum Stop: Hashable {
        case start, time, cancel, save
    }

    init(model: AppModel, person: Person, people: [Person], saved: @escaping () -> Void) {
        self.model = model
        self.person = person
        self.people = people
        self.saved = saved
        let prefill = Self.seriesPrefill(person: person)
        self.cadence = prefill.cadence
        self.start = prefill.start.localDate
        self.time = Calendar.current.date(
            bySettingHour: prefill.time.hour, minute: prefill.time.minute, second: 0, of: Date()
        )!
    }

    /// The prefill, read the way the detail line and the form read it: the
    /// stored day or the creation day (the core's effective start), the
    /// stored "HH:MM" or the core's 09:00 default, the stored cadence.
    static func seriesPrefill(
        person: Person
    ) -> (cadence: Cadence, start: CalendarDay, time: (hour: Int, minute: Int)) {
        let start = person.cadenceAnchor ?? CalendarDay(localDate: person.createdAt)
        var hour = 9
        var minute = 0
        if let stored = person.seriesTime, let colon = stored.firstIndex(of: ":"),
           let parsedHour = Int(stored[stored.startIndex..<colon]),
           let parsedMinute = Int(stored[stored.index(after: colon)...]) {
            hour = parsedHour
            minute = parsedMinute
        }
        return (person.cadence, start, (hour, minute))
    }

    var body: some View {
        FormSheet(title: "Edit series") {
            Section {
                Picker("Cadence", selection: $cadence) {
                    Text("Weekly").tag(Cadence.weekly)
                    Text("Biweekly").tag(Cadence.biweekly)
                    Text("Monthly").tag(Cadence.monthly)
                }
                DatePicker("Starts", selection: $start, displayedComponents: .date)
                    .accessibilityIdentifier(TomIdentifiers.seriesStart)
                    .focusable()
                    .focused($focused, equals: .start)
                DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier(TomIdentifiers.seriesTime)
                    .focusable()
                    .focused($focused, equals: .time)
            }
        } hidden: {
            #if DEBUG
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.seriesSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            focused = .start
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        do {
            _ = try model.service.setPersonSeries(
                personId: person.id,
                cadence: cadence,
                startDate: CalendarDay(localDate: start),
                seriesTime: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            )
            saved()
            dismiss()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    #if DEBUG
    private static let walkStops: [Stop] = [.start, .time, .cancel, .save]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .start: TomIdentifiers.seriesStart
        case .time: TomIdentifiers.seriesTime
        case .cancel: "cancel"
        case .save: TomIdentifiers.seriesSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .start: focused = .start
        case .time: focused = .time
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif
}
