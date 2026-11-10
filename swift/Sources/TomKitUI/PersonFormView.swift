import SwiftUI
import TomKit

/// The person form — `person_form.dart` ported as one sheet with two lives:
/// no editing id means add (greets its guest with "New person" and an **Add**
/// button), an id means edit (loads that person on appear, titled "Edit
/// person", its button "Save"). The field labels, the capitalized cadence
/// literals and the trim-then-blank-is-nothing cleaning are Dart's.
///
/// The name field takes focus on open — live's autofocus, and the reason the
/// typing tests land where they mean to. Return anywhere in the form fires
/// the save button, because it is the sheet's `defaultAction` — the same
/// channel the tests already press by typing at the focused field.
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
    @FocusState private var nameFocused: Bool

    public init(model: AppModel) {
        self.model = model
    }

    private var editing: Bool { model.personFormPersonId != nil }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing ? "Edit person" : "New person")
                .font(.headline)
            TextField("Name", text: $name)
                .focused($nameFocused)
                .accessibilityIdentifier(TomIdentifiers.personName)
            TextField("Email (optional)", text: $email)
                .accessibilityIdentifier(TomIdentifiers.personEmail)
            TextField("Team (optional)", text: $team)
                .accessibilityIdentifier(TomIdentifiers.personTeam)
            Picker("Cadence", selection: $cadence) {
                Text("No cadence").tag(Cadence.none)
                Text("Weekly").tag(Cadence.weekly)
                Text("Biweekly").tag(Cadence.biweekly)
                Text("Monthly").tag(Cadence.monthly)
            }
            .labelsHidden()
            TextField("Notes (optional)", text: $notes, axis: .vertical)
                .lineLimit(1...3)
                .accessibilityIdentifier(TomIdentifiers.personNotes)
            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(editing ? "Save" : "Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.personSave)
            }
        }
        .padding()
        .frame(width: 320)
        .onAppear {
            nameFocused = true
            guard let id = model.personFormPersonId else { return }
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
            }
        }
    }

    /// Dart's `_submit`: the name and notes trim, and an email or team that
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
