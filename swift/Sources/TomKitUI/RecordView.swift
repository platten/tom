import SwiftUI
import TomKit

/// Which person the record sheet opens for — the loaded name is all its
/// title needs (`MeetingEditTarget`'s shape; the detail already holds the
/// person, so nothing reloads here).
@MainActor
struct RecordTarget: Identifiable {
    let id: Int64
    let personName: String
}

/// The record screen — the old record screen ported as a sheet over the
/// person detail, hosted with the editor's `sheet(item:)` grammar: titled
/// "1:1 with {name}" with *no* delete (the old app's trash button was commented
/// out), the editor's same `DatePicker` replacing live's pick-date/pick-time
/// pair (Ruling C's reasoning about pickers applies unchanged — no test
/// moves the date), and the fields the old app labelled verbatim: Summary,
/// Duration (minutes), Channel (optional) with its hint, the Markdown notes
/// under "What did you talk about?" (the old app's minLines 4 with no ceiling — so
/// `4...`, where the editor keeps its own `4...10` because the ported editor had
/// maxLines 10), then the *new* section: "Action items" rows with the old app's
/// "Who does what by when?" prompt, a minus.circle remove button per row
/// (tooltip only in the old app — the New id `remove-item-i` stands in), and
/// "Add another item" growing rows. The old app opened focused on the summary with
/// one blank row; the blank stays blank until typed into, and
/// `AppModel.recordMeeting` drops the rows that never got words, as the old app's
/// `_save` trimmed-then-filtered them before sending.
///
/// Save is the sheet's `defaultAction` ("Save meeting") *and* the three
/// single-line prose fields carry `onSubmit { save() }` — the Task 11
/// finding: a Return typed into this shape of field never routes to the
/// default button on this OS, so the field-level handler is the reliable
/// half. The item rows instead carry `onSubmit { addItem() }` — the old app's own
/// onFieldSubmitted wiring, and the plan's Enter directive; plain fields
/// have no default action to double-fire.
///
/// Debug walk: real focus parks on the summary on open (the old app's autofocus —
/// every field starts empty, so the editor's whole-selection plumbing has
/// nothing to select here), while the *logical* walk parks on its first
/// declared stop, the date — the two channels stay separate by design, as
/// MeetingEditView's header tells.
@MainActor
struct RecordView: View {
    private let target: RecordTarget
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var when = Date()
    @State private var summary = ""
    @State private var durationText = ""
    @State private var channel = ""
    @State private var notes = ""
    /// The old app's `_itemControllers` started as a single blank controller.
    @State private var itemTexts: [String] = [""]
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var notesSelection: TextSelection?
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
    #endif

    /// The walk's stops in body order: the date, the three prose fields, the
    /// notes, then each item row (field, minus), the add button, and the
    /// bottom row's Cancel and Save.
    private enum Stop: Hashable {
        case date, summary, duration, channel, notes
        case item(Int), remove(Int), addItem, cancel, save
    }

    init(target: RecordTarget, model: AppModel) {
        self.target = target
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1:1 with \(target.personName)")
                .font(.headline)
            #if DEBUG
            // Nothing ever stacks above this sheet — the detail hosts it
            // over the pane and has no confirm of its own beneath this — so
            // its report is simply on while it is open, and the detail's
            // gate gained `recordTarget == nil` for exactly that.
            Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.focusReport)
            #endif
            DatePicker("", selection: $when, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .focused($focused, equals: .date)
            TextField("Summary", text: $summary, selection: $summarySelection)
                .accessibilityIdentifier(TomIdentifiers.summary)
                .focused($focused, equals: .summary)
                .onSubmit { save() }
            TextField("Duration (minutes)", text: $durationText, selection: $durationSelection)
                .accessibilityIdentifier(TomIdentifiers.duration)
                .focused($focused, equals: .duration)
                .onSubmit { save() }
            TextField(
                "Channel (optional)",
                text: $channel,
                selection: $channelSelection,
                prompt: Text("e.g. video call, office kitchen")
            )
            .accessibilityIdentifier(TomIdentifiers.channel)
            .focused($focused, equals: .channel)
            .onSubmit { save() }
            Text("What did you talk about?")
                .font(.title3)
            TextField("Markdown notes", text: $notes, selection: $notesSelection, axis: .vertical)
                .lineLimit(4...)
                .accessibilityIdentifier(TomIdentifiers.meetingNotes)
                .focused($focused, equals: .notes)
            Text("Action items")
                .font(.title3)
            ForEach(itemTexts.indices, id: \.self) { index in
                HStack {
                    TextField(
                        "Who does what by when?",
                        text: $itemTexts[index],
                        prompt: Text("Who does what by when?")
                    )
                    .labelsHidden()
                    .accessibilityIdentifier(TomIdentifiers.item(index: index))
                    .focused($focused, equals: .item(index))
                    .onSubmit { addItem() }
                    Button {
                        remove(index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove item")
                    .accessibilityIdentifier(TomIdentifiers.removeItem(index: index))
                    .disabled(itemTexts.count == 1)
                    .focused($focused, equals: .remove(index))
                    .onKeyPress(.return) {
                        remove(index)
                        return .handled
                    }
                }
            }
            Button {
                addItem()
            } label: {
                Label("Add another item", systemImage: "plus")
            }
            .accessibilityIdentifier(TomIdentifiers.addItem)
            .focused($focused, equals: .addItem)
            .onKeyPress(.return) {
                addItem()
                return .handled
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
                Button {
                    save()
                } label: {
                    Label("Save meeting", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.meetingSave)
                .focused($focused, equals: .save)
            }
        }
        .padding()
        .frame(width: 360)
        .onAppear {
            // Real focus for the typing channels first — the old app's autofocus
            // lands on the summary, and with every field empty there is
            // nothing for a whole-selection to do. Then the logical walk
            // parks on the first declared stop, the date, like every sheet
            // here.
            focused = .summary
            #if DEBUG
            walkedStop = .date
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
    /// The stops the walk visits, rebuilt each hop because the item rows
    /// appear and vanish underneath it — a stopped count would be a lie the
    /// day Enter grows a row.
    private func advanceWalk() {
        var stops: [Stop] = [.date, .summary, .duration, .channel, .notes]
        for index in itemTexts.indices {
            stops.append(.item(index))
            stops.append(.remove(index))
        }
        stops.append(.addItem)
        stops.append(.cancel)
        stops.append(.save)
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .date: "date"
        case .summary: TomIdentifiers.summary
        case .duration: TomIdentifiers.duration
        case .channel: TomIdentifiers.channel
        case .notes: TomIdentifiers.meetingNotes
        case .item(let i): TomIdentifiers.item(index: i)
        case .remove(let i): TomIdentifiers.removeItem(index: i)
        case .addItem: TomIdentifiers.addItem
        case .cancel: "cancel"
        case .save: TomIdentifiers.meetingSave
        }
    }

    private func activateWalked() {
        switch walkedStop {
        // The prose stops only take focus: the fields opened empty, so the
        // editor's whole-selection step has nothing to select (ledger note).
        case .date: focused = .date
        case .summary: focused = .summary
        case .duration: focused = .duration
        case .channel: focused = .channel
        case .notes: focused = .notes
        case .item(let i): focused = .item(i)
        case .remove(let i): remove(i)
        case .addItem: addItem()
        case .cancel: dismiss()
        case .save: save()
        case nil: break
        }
    }
    #endif

    /// The old app's `_addItem`: one more blank row, awaiting its words.
    private func addItem() {
        itemTexts.append("")
    }

    /// The old app's `_removeItem`, whose button is disabled at a single row — and
    /// the floor guards here too, because the debug walk bypasses AppKit's
    /// disabled enforcement (the ruling the remove-row port carries).
    private func remove(_ index: Int) {
        guard itemTexts.count > 1 else { return }
        itemTexts.remove(at: index)
    }

    /// The old app's `_save` through `AppModel.recordMeeting`: the two guards speak
    /// through published sentences and leave the sheet open to fix (live's
    /// snackbars and its stay), a throw lands as one sentence, and only a
    /// `true` dismisses — the old app popped the whole screen into silence.
    private func save() {
        do {
            if try model.recordMeeting(
                personId: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                notes: notes,
                occurredAt: when,
                itemTexts: itemTexts
            ) {
                dismiss()
            }
        } catch {
            model.publish("\(error)")
        }
    }
}
