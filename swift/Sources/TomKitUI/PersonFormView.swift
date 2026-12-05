import SwiftUI
import TomKit

/// The person form — one sheet with two lives: no editing id means add
/// (greets its guest with "New person" and an **Add** button), an id means
/// edit (loads that person on appear, titled "Edit person", its button
/// "Save"). The field labels, the capitalized cadence literals and the
/// trim-then-blank-is-nothing cleaning are long-standing tested prose.
///
/// The name field takes focus on open — the reason the
/// typing tests land where they mean to — with its text selected whole
/// (Ruling D), so the edit path's typing replaces the stored value instead
/// of appending to it. Return anywhere in the form fires the save button,
/// because it is the sheet's `defaultAction` — the same channel the tests
/// already press by typing at the focused field.
///
/// The cadence Picker is deliberately *not* a walk stop: the walk is the
/// list of drivable stops the tests name, and no test walks a cadence
/// (Ruling C's reasoning about pickers applies unchanged).
///
/// The form owns the series now: with a cadence chosen, a **Starts** day
/// picker and a **Time** hour picker follow the cadence section, and the
/// submit sends the day and hour with the draft (`cadenceAnchor` and
/// `seriesTime`). A `.none` cadence hides both and clears both — one write
/// takes the series with the day and the hour. The edit path prefills from
/// the stored person: the anchor day (falling back to the local day of
/// `createdAt`, the core's own effective start) and the stored hour
/// (falling back to 09:00, the core's own default).
@MainActor
public struct PersonFormView: View {
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var email = ""
    @State private var team = ""
    @State private var notes = ""
    @State private var cadence: Cadence = .weekly
    @State private var startDate = CalendarDay(localDate: Date()).localDate
    @State private var startTime: Date = {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
    }()
    @State private var nameSelection: TextSelection?
    @State private var emailSelection: TextSelection?
    @State private var teamSelection: TextSelection?
    @State private var notesSelection: TextSelection?
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the four fields, the series pickers
    /// (only while a cadence is chosen), then the bottom row's Cancel and
    /// Save.
    private enum Stop: Hashable {
        case name, email, team, notes, starts, time, cancel, save
    }

    public init(model: AppModel) {
        self.model = model
    }

    private var editing: Bool { model.personFormPersonId != nil }

    public var body: some View {
        FormSheet(title: editing ? "Edit person" : "New person") {
            Section {
                TextField("Name", text: $name, selection: $nameSelection)
                    .focused($focused, equals: .name)
                    .accessibilityIdentifier(TomIdentifiers.personName)
                    .onSubmit { submit() }
                TextField("Email (optional)", text: $email, selection: $emailSelection)
                    .focused($focused, equals: .email)
                    .accessibilityIdentifier(TomIdentifiers.personEmail)
                    .onSubmit { submit() }
                TextField("Team (optional)", text: $team, selection: $teamSelection)
                    .focused($focused, equals: .team)
                    .accessibilityIdentifier(TomIdentifiers.personTeam)
                    .onSubmit { submit() }
            }
            Section {
                Picker("Cadence", selection: $cadence) {
                    Text("No cadence").tag(Cadence.none)
                    Text("Weekly").tag(Cadence.weekly)
                    Text("Biweekly").tag(Cadence.biweekly)
                    Text("Monthly").tag(Cadence.monthly)
                }
                TextField("Notes (optional)", text: $notes, selection: $notesSelection, axis: .vertical)
                    .lineLimit(1...3)
                    .focused($focused, equals: .notes)
                    .accessibilityIdentifier(TomIdentifiers.personNotes)
            }
            // The series' own shape: only while a cadence stands. A `.none`
            // cadence removes the controls and clears the fields it clears.
            if cadence != .none {
                Section {
                    DatePicker("Starts", selection: $startDate, displayedComponents: .date)
                        .focused($focused, equals: .starts)
                        .accessibilityIdentifier(TomIdentifiers.personStarts)
                    DatePicker("Time", selection: $startTime, displayedComponents: .hourAndMinute)
                        .focused($focused, equals: .time)
                        .accessibilityIdentifier(TomIdentifiers.personTime)
                }
            }
        } hidden: {
            #if DEBUG
            // Nothing ever stacks above this sheet — the shell hosts it over
            // the whole pane — so its report is simply on while it is open,
            // and the panes underneath gate theirs on `personFormPresented`.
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
                Button(editing ? "Save" : "Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.personSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            // Real focus and the edit-path load; the walk's park on the name
            // and its claim follow at the chain's foot, through
            // `FocusWalkModifier`.
            focused = .name
            if let id = model.personFormPersonId {
                do {
                    let person = try model.service.getPerson(id: id)
                    name = person.name
                    email = person.email ?? ""
                    team = person.team ?? ""
                    notes = person.notes
                    cadence = person.cadence
                    // The effective start, read the way the detail line and
                    // the core read it: the stored day, else the local day of
                    // the creation instant.
                    startDate = (person.cadenceAnchor ?? CalendarDay(localDate: person.createdAt))
                        .localDate
                    startTime = Self.timePickerDate(person.seriesTime)
                } catch {
                    // A person that cannot be read gets no form at all:
                    // one published sentence, and the sheet closes.
                    model.publish("\(error)")
                    model.personFormPresented = false
                    return
                }
            }
            // The field real focus is in gets its text selected whole — on
            // the add path there is nothing to select and `.whole` is nil.
            nameSelection = .whole(name)
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    /// The stops in body order — the four fields, the two series pickers
    /// while a cadence stands, and the bottom row's two buttons; dynamic in
    /// the cadence, never empty.
    private var walkStops: [Stop] {
        var stops: [Stop] = [.name, .email, .team, .notes]
        if cadence != .none {
            stops.append(contentsOf: [.starts, .time])
        }
        stops.append(contentsOf: [.cancel, .save])
        return stops
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .name: TomIdentifiers.personName
        case .email: TomIdentifiers.personEmail
        case .team: TomIdentifiers.personTeam
        case .notes: TomIdentifiers.personNotes
        case .starts: TomIdentifiers.personStarts
        case .time: TomIdentifiers.personTime
        case .cancel: "cancel"
        case .save: TomIdentifiers.personSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .name:
            focused = .name
            nameSelection = .whole(name)
        case .email:
            focused = .email
            emailSelection = .whole(email)
        case .team:
            focused = .team
            teamSelection = .whole(team)
        case .notes:
            focused = .notes
            notesSelection = .whole(notes)
        case .starts:
            focused = .starts
        case .time:
            focused = .time
        case .cancel: dismiss()
        case .save: submit()
        }
    }
    #endif

    /// What the save button does: the name and notes trim, and an email or
    /// team that trims to nothing *is* nothing (cleaned to nil, which the
    /// wire stores as nil). A throw — an empty name reaching the core —
    /// lands as one published sentence and leaves the sheet open to fix
    /// rather than closing silently.
    private func submit() {
        func cleaned(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        // The series fields ride with the draft: a `.none` cadence clears
        // both (the core takes the day and the hour with the cadence),
        // anything else sends the pickers' own day and hour.
        let calendar = Calendar.current
        let anchor: CalendarDay?
        let seriesTime: String?
        if cadence == .none {
            anchor = nil
            seriesTime = nil
        } else {
            anchor = CalendarDay(localDate: startDate)
            let parts = calendar.dateComponents([.hour, .minute], from: startTime)
            seriesTime = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        let draft = PersonDraft(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            email: cleaned(email),
            team: cleaned(team),
            cadence: cadence,
            cadenceAnchor: anchor,
            seriesTime: seriesTime,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try model.submitPerson(draft: draft)
        } catch {
            model.publish("\(error)")
        }
    }

    /// The stored "HH:MM" onto a picker `Date` — the hour on *today*, since
    /// the picker only keeps the hour/minute. Absent or unreadable, the
    /// core's own default hour.
    private static func timePickerDate(_ stored: String?) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if let stored, let colon = stored.firstIndex(of: ":"),
           let hour = Int(stored[stored.startIndex..<colon]),
           let minute = Int(stored[stored.index(after: colon)...]) {
            return calendar.date(byAdding: .hour, value: hour,
                                 to: calendar.date(byAdding: .minute, value: minute, to: today)!)!
        }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today)!
    }
}
