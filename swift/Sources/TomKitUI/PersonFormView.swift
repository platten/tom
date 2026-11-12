import SwiftUI
import TomKit

/// The person form — the old person form ported as one sheet with two lives:
/// no editing id means add (greets its guest with "New person" and an **Add**
/// button), an id means edit (loads that person on appear, titled "Edit
/// person", its button "Save"). The field labels, the capitalized cadence
/// literals and the trim-then-blank-is-nothing cleaning are the old app's.
///
/// The name field takes focus on open — live's autofocus, and the reason the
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
/// The draft carries no anchor: live's form had no anchor control either, and
/// on the edit path `AppModel.submitPerson` overwrites whatever the draft
/// claims with the stored person's anchor anyway. On the add path a nil
/// anchor is what live's FAB sent, and the core has always accepted it.
@MainActor
public struct PersonFormView: View {
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var email = ""
    @State private var team = ""
    @State private var notes = ""
    @State private var cadence: Cadence = .weekly
    @State private var nameSelection: TextSelection?
    @State private var emailSelection: TextSelection?
    @State private var teamSelection: TextSelection?
    @State private var notesSelection: TextSelection?
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
    #endif

    /// The walk's stops in body order: the four fields, then the bottom row's
    /// Cancel and Save.
    private enum Stop: Hashable {
        case name, email, team, notes, cancel, save
    }

    public init(model: AppModel) {
        self.model = model
    }

    private var editing: Bool { model.personFormPersonId != nil }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing ? "Edit person" : "New person")
                .font(.headline)
            #if DEBUG
            // Nothing ever stacks above this sheet — the shell hosts it over
            // the whole pane — so its report is simply on while it is open,
            // and the panes underneath gate theirs on `personFormPresented`.
            Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.focusReport)
            #endif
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
            Picker("Cadence", selection: $cadence) {
                Text("No cadence").tag(Cadence.none)
                Text("Weekly").tag(Cadence.weekly)
                Text("Biweekly").tag(Cadence.biweekly)
                Text("Monthly").tag(Cadence.monthly)
            }
            .labelsHidden()
            TextField("Notes (optional)", text: $notes, selection: $notesSelection, axis: .vertical)
                .lineLimit(1...3)
                .focused($focused, equals: .notes)
                .accessibilityIdentifier(TomIdentifiers.personNotes)
            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
                Button(editing ? "Save" : "Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.personSave)
                .focused($focused, equals: .save)
            }
        }
        .padding()
        .frame(width: 320)
        .onAppear {
            focused = .name
            #if DEBUG
            walkedStop = .name
            focusToken = model.claimTestFocus()
            #endif
            if let id = model.personFormPersonId {
                do {
                    let person = try model.service.getPerson(id: id)
                    name = person.name
                    email = person.email ?? ""
                    team = person.team ?? ""
                    notes = person.notes
                    cadence = person.cadence
                } catch {
                    // Live loaded the person *before* opening the dialog; the
                    // failure there never showed a form. Here the same outcome —
                    // one sentence, no form — takes two lines instead.
                    model.publish("\(error)")
                    model.personFormPresented = false
                    return
                }
            }
            // The field real focus is in gets its text selected whole — on
            // the add path there is nothing to select and `.whole` is nil.
            nameSelection = .whole(name)
        }
        .onDisappear {
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
        }
        .onChange(of: model.testFocusTick) { _, _ in
            #if DEBUG
            if let focusToken, model.isTestFocusOwner(focusToken) {
                advanceWalk()
            }
            #endif
        }
        .onChange(of: model.testActivateTick) { _, _ in
            #if DEBUG
            if let focusToken, model.isTestFocusOwner(focusToken) {
                activateWalked()
            }
            #endif
        }
    }

    #if DEBUG
    private func advanceWalk() {
        let stops: [Stop] = [.name, .email, .team, .notes, .cancel, .save]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .name: TomIdentifiers.personName
        case .email: TomIdentifiers.personEmail
        case .team: TomIdentifiers.personTeam
        case .notes: TomIdentifiers.personNotes
        case .cancel: "cancel"
        case .save: TomIdentifiers.personSave
        }
    }

    private func activateWalked() {
        switch walkedStop {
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
        case .cancel: dismiss()
        case .save: submit()
        case nil: break
        }
    }
    #endif

    /// The old app's `_submit`: the name and notes trim, and an email or team that
    /// trims to nothing *is* nothing (its `_clean` returned null, which the
    /// wire stores as null). A throw — an empty name reaching the core —
    /// lands as one published sentence and leaves the sheet open to fix,
    /// which is live's `showError` and stay.
    private func submit() {
        func cleaned(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let draft = PersonDraft(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            email: cleaned(email),
            team: cleaned(team),
            cadence: cadence,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try model.submitPerson(draft: draft)
        } catch {
            model.publish("\(error)")
        }
    }
}
