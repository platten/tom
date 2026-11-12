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

/// The item text editor — the old person screen's `_editItem` dialog ported as
/// a sheet: titled "Edit item", one field (identifier `item-edit`) with
/// The old app's hint, Cancel, and a Save that only closes the sheet when
/// `renameItem` accepted the text — an empty-after-trim rename publishes
/// "An item needs text" and stays open to fix, live's snackbar-and-stay.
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
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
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
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit item")
                .font(.headline)
            #if DEBUG
            Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.focusReport)
            #endif
            TextField("Who does what by when?", text: $text, selection: $selection)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(TomIdentifiers.itemEdit)
                .focused($focused, equals: .field)
            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.itemEditSave)
                .focused($focused, equals: .save)
            }
        }
        .padding()
        .frame(width: 320)
        .onAppear {
            focused = .field
            selection = .whole(text)
            #if DEBUG
            walkedStop = .field
            focusToken = model.claimTestFocus()
            #endif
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
        let stops: [Stop] = [.field, .cancel, .save]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .field: TomIdentifiers.itemEdit
        case .cancel: "cancel"
        case .save: TomIdentifiers.itemEditSave
        }
    }

    private func activateWalked() {
        switch walkedStop {
        case .field:
            focused = .field
            selection = .whole(text)
        case .cancel: dismiss()
        case .save: save()
        case nil: break
        }
    }
    #endif

    /// Live's `_editItem` after the dialog: trim-guarded through
    /// `renameItem` (which publishes its own refusal sentence), close only on
    /// a save that happened.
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
