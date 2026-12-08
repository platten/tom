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

/// The record screen, a sheet over the person detail, hosted with the
/// editor's `sheet(item:)` grammar: titled "1:1 with {name}" with *no*
/// delete (one was commented out long ago and never came back), the
/// editor's same `DatePicker` in place of the pick-date/pick-time pair
/// (Ruling C's reasoning about pickers applies unchanged — no test
/// moves the date), and the same field labels verbatim: Summary,
/// Duration (minutes), Channel (optional) with its hint, then the four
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
/// And a Return typed into the four note fields is intercepted
/// (`ReturnInsertsNewLine`) to land as a newline: left to the field editor
/// it committed the field and re-armed it with everything selected, so the
/// next keystroke replaced the whole text — the second line was never
/// reachable by typing.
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
    @State private var roses = ""
    @State private var thorns = ""
    @State private var helpNeeded = ""
    @State private var notes = ""
    /// A single blank row to start, awaiting its words.
    @State private var itemTexts: [String] = [""]
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var rosesSelection: TextSelection?
    @State private var thornsSelection: TextSelection?
    @State private var helpNeededSelection: TextSelection?
    @State private var notesSelection: TextSelection?
    @FocusState private var focused: Stop?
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
    /// four note fields, then each item row (field, minus), the add button,
    /// and the bottom row's Cancel and Save.
    private enum Stop: Hashable {
        case date, summary, duration, channel, roses, thorns, help, notes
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
            }
            Section("Roses (wins, things going well)") {
                TextField("Roses", text: $roses, selection: $rosesSelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(22...)
                    .accessibilityIdentifier(TomIdentifiers.meetingRoses)
                    .focused($focused, equals: .roses)
                    .returnInsertsNewLine(text: $roses, selection: $rosesSelection)
            }
            Section("Thorns (challenges, frustrations, blockers)") {
                TextField("Thorns", text: $thorns, selection: $thornsSelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(22...)
                    .accessibilityIdentifier(TomIdentifiers.meetingThorns)
                    .focused($focused, equals: .thorns)
                    .returnInsertsNewLine(text: $thorns, selection: $thornsSelection)
            }
            Section("Help Needed (support requested)") {
                TextField("Help Needed", text: $helpNeeded, selection: $helpNeededSelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(22...)
                    .accessibilityIdentifier(TomIdentifiers.meetingHelpNeeded)
                    .focused($focused, equals: .help)
                    .returnInsertsNewLine(text: $helpNeeded, selection: $helpNeededSelection)
            }
            Section("Other Notes") {
                TextField("Other Notes", text: $notes, selection: $notesSelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(22...)
                    .accessibilityIdentifier(TomIdentifiers.meetingNotes)
                    .focused($focused, equals: .notes)
                    .returnInsertsNewLine(text: $notes, selection: $notesSelection)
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
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    /// The stops the walk visits, rebuilt at every body evaluation because
    /// the item rows appear and vanish underneath it — a stopped count would
    /// be a lie the day Enter grows a row. The date always leads, so this
    /// list is never empty.
    private var walkStops: [Stop] {
        var stops: [Stop] = [.date, .summary, .duration, .channel, .roses, .thorns, .help, .notes]
        for index in itemTexts.indices {
            stops.append(.item(index))
            stops.append(.remove(index))
        }
        stops.append(.addItem)
        stops.append(.cancel)
        stops.append(.save)
        return stops
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .date: "date"
        case .summary: TomIdentifiers.summary
        case .duration: TomIdentifiers.duration
        case .channel: TomIdentifiers.channel
        case .roses: TomIdentifiers.meetingRoses
        case .thorns: TomIdentifiers.meetingThorns
        case .help: TomIdentifiers.meetingHelpNeeded
        case .notes: TomIdentifiers.meetingNotes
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
        case .roses: focused = .roses
        case .thorns: focused = .thorns
        case .help: focused = .help
        case .notes: focused = .notes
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

    /// Save through `AppModel.recordMeeting`: the two guards speak through
    /// published sentences and leave the sheet open to fix, a throw lands as
    /// one sentence, and only a `true` dismisses — the screen this replaced
    /// popped even when nothing had been saved.
    private func save() {
        do {
            if try model.recordMeeting(
                personId: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                notes: MeetingNotes(
                    roses: roses,
                    thorns: thorns,
                    helpNeeded: helpNeeded,
                    otherNotes: notes
                ),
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
