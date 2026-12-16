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

// Hints are presentation only, not part of the frozen label. Only the
// built-in key/label pairs get them; a renamed or custom field speaks for itself.
extension MeetingField {
    var noteHeading: String {
        switch (key, label) {
        case ("roses", "Roses"): "Roses (wins, things going well)"
        case ("thorns", "Thorns"): "Thorns (challenges, frustrations, blockers)"
        case ("help_needed", "Help Needed"): "Help Needed (support requested)"
        default: label
        }
    }

    var hasNote: Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The record screen, a sheet over the person detail, hosted with the
/// editor's `sheet(item:)` grammar: titled "1:1 with {name}" with *no*
/// delete (one was commented out long ago and never came back), the
/// editor's same `DatePicker` in place of the pick-date/pick-time pair
/// (Ruling C's reasoning about pickers applies unchanged — no test
/// moves the date), and the same field labels verbatim: Summary,
/// Duration (minutes), Channel (optional) with its hint, then the schema’s
/// note fields — **Roses (wins, things going well)**, **Thorns
/// (challenges, frustrations, blockers)**, **Help Needed (support
/// requested)**, **Other Notes** — each twenty-two lines with no ceiling
/// (so `22...`, where the editor keeps its own `4...10` because it has
/// always had a ten-line ceiling), then the *new* section: "Action items" rows with
/// the "Who does what by when?" prompt, a minus.circle remove button per row
/// (a tooltip alone used to stand for it — the New id `remove-item-i`
/// stands in), and "Add another item" growing rows. Opening has always
/// parked focus on the summary with one blank row; the blank stays blank
/// until typed into, and `AppModel.recordMeeting` drops the rows that never
/// got words, trimmed-then-filtered as saving has always done before sending.
///
/// Save is the sheet's `defaultAction` ("Save meeting") *and* the three
/// single-line prose fields carry `onSubmit { save() }` — the finding:
/// a Return typed into this shape of field never routes to the
/// default button on this OS, so the field-level handler is the reliable
/// half. The item rows instead carry `onSubmit { addItem() }` — growing a
/// row on Enter has always been their wiring; plain fields have no default
/// action to double-fire.
///
/// The note fields are native markdown editors (`MarkdownNoteEditor`): raw
/// Markdown typed in, styled in place over the same block parser the viewer
/// uses, inactive delimiters visually hidden while the caret's line shows
/// its source. A Return lands as a newline through the text view's own
/// editing system — the old field-editor interception is gone with the
/// SwiftUI TextField it patched.
///
/// Debug walk: real focus parks on the summary on open (the autofocus on
/// opening — every field starts empty, so the editor's whole-selection
/// plumbing has nothing to select here), while the *logical* walk parks on
/// its first declared stop, the date — the two channels stay separate by
/// design, as MeetingEditView's header tells.
@MainActor
struct RecordView: View {
    private let target: RecordTarget
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var when = Date()
    @State private var summary = ""
    @State private var durationText = ""
    @State private var channel = ""
    /// A single blank row to start, awaiting its words.
    @State private var itemTexts: [String] = [""]
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var fields: [MeetingField] = []
    @State private var schemaLoaded = false

    @FocusState private var focused: Stop?

    /// The validation error from the last save attempt, rendered in-body below
    /// the form. The model's guards store their sentence in
    /// `lastFormRejection` instead of publishing: the report banners ride over
    /// the window *beneath* this modal sheet — invisible while the sheet is up
    /// — so the sheet reads the stored sentence and draws it itself. Editing
    /// either guarded field clears it.
    @State private var validationError: String?

    /// The note field the walk granted focus to — plain state, not the focus
    /// system's: the editor is an NSViewRepresentable the focus system cannot
    /// reach, and a `@FocusState` write does not re-render a view that reads
    /// it as a plain value. This is what the editor's `isFocused` rides on.
    @State private var fieldFocus: String?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
    /// The walk claim this screen took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this screen owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the date, the three prose fields, the
    /// note fields, then each item row (field, minus), the add button,
    /// and the bottom row's Cancel and Save.
    private enum Stop: Hashable {
        case date, summary, duration, channel
        case field(String)
        case item(Int), remove(Int), addItem, cancel, save
    }

    init(target: RecordTarget, model: AppModel) {
        self.target = target
        self.model = model
    }

    var body: some View {
        FormSheet(title: "1:1 with \(target.personName)", idealWidth: 552) {
            Section {
                DatePicker(
                    "When", selection: $when, displayedComponents: [.date, .hourAndMinute]
                )
                .focused($focused, equals: .date)
                TextField("Summary", text: $summary, selection: $summarySelection)
                    .accessibilityIdentifier(TomIdentifiers.summary)
                    .focused($focused, equals: .summary)
                    .onSubmit { save() }
                    .onChange(of: summary) { _, _ in validationError = nil }
                TextField("Duration (minutes)", text: $durationText, selection: $durationSelection)
                    .accessibilityIdentifier(TomIdentifiers.duration)
                    .focused($focused, equals: .duration)
                    .onSubmit { save() }
                    .onChange(of: durationText) { _, _ in validationError = nil }
                TextField(
                    "Channel (optional)",
                    text: $channel,
                    selection: $channelSelection,
                    prompt: Text("e.g. video call, office kitchen")
                )
                .accessibilityIdentifier(TomIdentifiers.channel)
                .focused($focused, equals: .channel)
                .onSubmit { save() }
            }
            if let validationError {
                Section {
                    Label(validationError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier(TomIdentifiers.validationError)
                }
            }
            if let warning = model.schemaWarning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier(TomIdentifiers.schemaWarning)
                }
            }
            ForEach($fields, id: \.key) { $field in
                Section(field.noteHeading) {
                    // The native editor: raw Markdown typed in, presentation
                    // styled in place. The sheet's `focused` state is the
                    // single focus truth — the editor asks AppKit for it and
                    // reports its own becoming and resigning back into it.
                    MarkdownNoteEditor(
                        text: $field.value,
                        label: field.label,
                        identifier: TomIdentifiers.meetingField(key: field.key),
                        isFocused: fieldFocus == field.key,
                        onFocusChange: { became in
                            if became {
                                fieldFocus = field.key
                            } else if fieldFocus == field.key {
                                fieldFocus = nil
                            }
                        },
                        // The editor reports typed text here. Writing through the
                        // @State array (a fresh copy) is the reliable path: a
                        // ForEach item binding captured in an escaping closure
                        // writes to a stale snapshot, and the reconcile then
                        // chases its own tail.
                        onTextChange: { newText in
                            if let i = fields.firstIndex(where: { $0.key == field.key }) {
                                var updated = fields
                                updated[i].value = newText
                                fields = updated
                            }
                        },
                        onTab: { shift in traverse(from: .field(field.key), shift: shift) },
                        minLines: 22,
                        maxLines: nil
                    )
                }
            }
            Section("Action items") {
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
                            Image(systemName: "minus.circle.fill")
                                .symbolRenderingMode(.hierarchical)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove item")
                        .accessibilityLabel("Remove item")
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
                    Label("Add another item", systemImage: "plus.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(TomIdentifiers.addItem)
                .focused($focused, equals: .addItem)
                .onKeyPress(.return) {
                    addItem()
                    return .handled
                }
            }
        } hidden: {
            #if DEBUG
            // Nothing ever stacks above this sheet — the detail hosts it
            // over the pane and has no confirm of its own beneath this — so
            // its report is simply on while it is open, and the detail's
            // gate gained `recordTarget == nil` for exactly that.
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
                Button("Save meeting") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.meetingSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            // Real focus for the typing channels — the autofocus on opening
            // lands on the summary, and with every field empty there is
            // nothing for a whole-selection to do; the walk's park on its
            // first declared stop, the date, and its claim follow beside it,
            // through `FocusWalkModifier` on this chain, like every sheet
            // here.
            focused = .summary
            do {
                fields = try model.recordFields()
                schemaLoaded = true
            } catch {
                model.publish("\(error)")
                dismiss()
            }
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// The stops the walk visits, rebuilt at every body evaluation because
    /// the item rows appear and vanish underneath it — a stopped count would
    /// be a lie the day Enter grows a row. The date always leads, so this
    /// list is never empty. Tab and Shift-Tab walk the same list.
    private var walkStops: [Stop] {
        var stops: [Stop] = [.date, .summary, .duration, .channel]
        stops += fields.map { .field($0.key) }
        for index in itemTexts.indices {
            stops.append(.item(index))
            stops.append(.remove(index))
        }
        stops.append(.addItem)
        stops.append(.cancel)
        stops.append(.save)
        return stops
    }

    /// Tab and Shift-Tab move focus to the neighbouring stop — focusing
    /// without activating, because a Tab into Cancel must not dismiss. The
    /// editor hands the keystroke here; an unhandled Tab (the list's ends)
    /// falls through to the text view.
    private func traverse(from stop: Stop, shift: Bool) -> Bool {
        let stops = walkStops
        guard let index = stops.firstIndex(of: stop) else { return false }
        let next = shift ? stops.index(before: index) : stops.index(after: index)
        guard stops.indices.contains(next) else { return false }
        focused = stops[next]
        return true
    }

    #if DEBUG
    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .date: "date"
        case .summary: TomIdentifiers.summary
        case .duration: TomIdentifiers.duration
        case .channel: TomIdentifiers.channel
        case .field(let key): TomIdentifiers.meetingField(key: key)
        case .item(let i): TomIdentifiers.item(index: i)
        case .remove(let i): TomIdentifiers.removeItem(index: i)
        case .addItem: TomIdentifiers.addItem
        case .cancel: "cancel"
        case .save: TomIdentifiers.meetingSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        // The prose stops only take focus: the fields opened empty, so the
        // editor's whole-selection step has nothing to select here.
        case .date: focused = .date
        case .summary: focused = .summary
        case .duration: focused = .duration
        case .channel: focused = .channel
        case .field(let key):
            fieldFocus = key
        case .item(let i): focused = .item(i)
        case .remove(let i): remove(i)
        case .addItem: addItem()
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif

    /// One more blank row, awaiting its words.
    private func addItem() {
        itemTexts.append("")
    }

    /// Remove a row; its button is disabled at a single row — and the floor
    /// guards here too, because the debug walk bypasses AppKit's disabled
    /// enforcement.
    private func remove(_ index: Int) {
        guard itemTexts.count > 1 else { return }
        itemTexts.remove(at: index)
    }

    /// Save through `AppModel.recordMeeting`: the two guards store their
    /// sentence in `lastFormRejection` and leave the sheet open to fix — the
    /// sheet draws it in-body, the published banners riding over the window
    /// beneath this modal — a throw lands as one published sentence, and only
    /// a `true` dismisses; the screen this replaced popped even when nothing
    /// had been saved.
    private func save() {
        guard schemaLoaded else { return }
        do {
            if try model.recordMeeting(
                personId: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                occurredAt: when,
                itemTexts: itemTexts,
                fields: fields
            ) {
                dismiss()
            } else {
                validationError = model.lastFormRejection
            }
        } catch {
            model.publish("\(error)")
        }
    }
}
