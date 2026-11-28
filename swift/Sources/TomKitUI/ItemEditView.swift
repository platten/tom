import SwiftUI
import TomKit

/// Which item the text editor is editing, reduced to what the sheet reads —
/// the same shape as `ArchiveTarget`: the sheet re-reads nothing and holds no
/// live model object.
@MainActor
struct ItemEditTarget: Identifiable {
    let id: Int64
    let initialText: String
}

/// The item text editor, presented as a sheet: titled "Edit item", one field
/// (identifier `item-edit`) with its hint, Cancel, and a Save that only
/// closes the sheet when `renameItem` accepted the text — an empty-after-trim
/// rename publishes "An item needs text" and stays open to fix rather than
/// closing silently.
///
/// The field opens focused with its whole text selected (Ruling D): the
/// pre-filled text is what a rename replaces, and the selection is what
/// makes typing a replacement rather than an append. Save is the sheet's
/// `defaultAction`, so Return from the field fires it — the same channel the
/// tests' `tap` already presses.
///
/// The debug walk joins the sheet protocol: claim above the presenter, park
/// on the first declared stop, report while open, release on dismiss; the
/// detail hides its own report while this sheet is up.
@MainActor
struct ItemEditView: View {
    private let target: ItemEditTarget
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var selection: TextSelection?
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

    private enum Stop: Hashable {
        case field, cancel, save
    }

    init(target: ItemEditTarget, model: AppModel) {
        self.target = target
        self.model = model
        _text = State(initialValue: target.initialText)
    }

    var body: some View {
        FormSheet(title: "Edit item") {
            Section {
                // `onSubmit` as well as the default action: inside a grouped
                // form the field is no longer the rounded-border style whose
                // Return routed to the default button, and the meeting
                // editor's witness says a plain-style field's Return never
                // does — the field-level handler is the reliable half.
                TextField(
                    "Item", text: $text, selection: $selection,
                    prompt: Text("Who does what by when?")
                )
                .labelsHidden()
                .accessibilityIdentifier(TomIdentifiers.itemEdit)
                .focused($focused, equals: .field)
                .onSubmit { save() }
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
                .accessibilityIdentifier(TomIdentifiers.itemEditSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            focused = .field
            selection = .whole(text)
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    private static let walkStops: [Stop] = [.field, .cancel, .save]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .field: TomIdentifiers.itemEdit
        case .cancel: "cancel"
        case .save: TomIdentifiers.itemEditSave
        }
    }

    /// The stop's real action: the field takes the caret with its whole text
    /// selected again (the opening's work, re-done on a re-visit), Cancel
    /// dismisses, Save saves — the same calls the buttons and Return make.
    private func activate(_ stop: Stop) {
        switch stop {
        case .field:
            focused = .field
            selection = .whole(text)
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif

    /// What Save does: trim-guarded through `renameItem` (which publishes its
    /// own refusal sentence), close only on a save that happened.
    private func save() {
        do {
            if try model.renameItem(id: target.id, text: text) {
                dismiss()
            }
        } catch {
            model.publish("\(error)")
        }
    }
}
