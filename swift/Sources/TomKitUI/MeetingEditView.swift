import SwiftUI
import TomKit

/// Which meeting the editor opens, reduced to what its title needs — the
/// meeting itself is loaded on appear (`MeetingEditView` reads, then edits;
/// the store holds no stale copy worth threading through the sheet).
@MainActor
struct MeetingEditTarget: Identifiable {
    let id: Int64
    let personName: String
}

/// The meeting editor, a sheet over the detail (Ruling I): titled "1:1 with
/// {name}", a delete in the title row asking through its own confirm, and
/// the four fields labelled verbatim — Summary, Duration (minutes), Channel
/// (optional) with its hint, and the Markdown notes under their "What did
/// you talk about?" header. Date and time ride one `DatePicker`; no test
/// moves the date, and the pick-date/pick-time button pair it replaced had
/// no drivable channel to aim at (Ruling C's reasoning about pickers
/// applies).
///
/// Save is the sheet's `defaultAction` ("Save changes") *and* the three
/// single-line fields carry `onSubmit { save() }` — a witnessed RED: a
/// Return typed into this sheet's plain-style summary field never reached
/// the default button (the sheet stayed open under the walk, while the item
/// editor's rounded-border field routed the same keystroke fine). The
/// field-level handler is the reliable half; `defaultAction` keeps the
/// prominent-button's keyboard meaning and its routing where it works. The
/// summary field opens focused with its text selected (Ruling D), so a typed
/// rename replaces. `AppModel.saveMeeting` re-runs the guards ("A summary
/// is required" / "Duration must be a number") and only a `true` closes the
/// sheet.
///
/// Delete confirms into the same success-only shape as the archive sheet:
/// the confirm dismisses, the delete runs, and only on success does the
/// editor itself close — a failed delete must leave it open under a
/// published sentence.
///
/// Debug walk: the sheet claims above the detail and parks on its first
/// declared stop (the toolbar's delete), while *real* focus parks on the
/// summary field for the typing channels — the two channels are separate by
/// design (PeopleView's header tells why).
@MainActor
struct MeetingEditView: View {
    private let target: MeetingEditTarget
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var when = Date()
    @State private var summary = ""
    @State private var durationText = ""
    @State private var channel = ""
    @State private var notes = ""
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var notesSelection: TextSelection?
    @State private var confirmPresented = false
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park above the detail,
    /// release, tick answers — lives in `FocusWalkModifier`.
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

    /// The walk's stops in body order: toolbar delete first, then the date,
    /// the four fields, then the bottom row's Cancel and Save.
    private enum Stop: Hashable {
        case delete, date, summary, duration, channel, notes, cancel, save
    }

    init(target: MeetingEditTarget, model: AppModel) {
        self.target = target
        self.model = model
    }

    var body: some View {
        FormSheet(title: "1:1 with \(target.personName)") {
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
            Section("What did you talk about?") {
                TextField(
                    "Markdown notes", text: $notes, selection: $notesSelection,
                    prompt: Text("Markdown notes"), axis: .vertical
                )
                .labelsHidden()
                .lineLimit(4...10)
                .accessibilityIdentifier(TomIdentifiers.meetingNotes)
                .focused($focused, equals: .notes)
            }
        } hidden: {
            #if DEBUG
            // The one-visible-report rule reaches one level deeper than the
            // panes: while *this* sheet's confirm is up, its report hides and
            // the confirm's speaks — two reports on screen would leave a
            // walk-reading test polling whichever match lands first.
            if !confirmPresented, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            // Delete sits apart from Cancel and Save, in the sheet's
            // destructive slot, and asks through its own confirm.
            ToolbarItem(placement: .destructiveAction) {
                Button(role: .destructive) {
                    askDelete()
                } label: {
                    Label("Delete meeting", systemImage: "trash")
                }
                .help("Delete meeting")
                .accessibilityIdentifier(TomIdentifiers.delete)
                .focused($focused, equals: .delete)
                .onKeyPress(.return) {
                    askDelete()
                    return .handled
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save changes") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.meetingSave)
                .focused($focused, equals: .save)
            }
        }
        .onAppear {
            // Real focus for the typing channels (the granted focus
            // selects, Ruling D) and the read; the walk's park on the first
            // declared stop — the toolbar's delete — and its claim above the
            // detail follow beside them, through `FocusWalkModifier` on this
            // chain, like every sheet here.
            focused = .summary
            load()
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
        .sheet(isPresented: $confirmPresented) {
            MeetingDeleteConfirmView(
                meetingId: target.id,
                meetingSummary: summary,
                personName: target.personName,
                model: model
            ) {
                dismiss()
            }
        }
    }

    #if DEBUG
    /// The eight stops, in body order — delete, date, the four fields, the
    /// bottom row's two buttons; static and never empty.
    private static let walkStops: [Stop] = [.delete, .date, .summary, .duration, .channel, .notes, .cancel, .save]

    /// The date stop reports as "date" — the New sibling of the sheets'
    /// "cancel" convention: no identifier lives on a `DatePicker`, and no
    /// test walks toward it.
    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .delete: TomIdentifiers.delete
        case .date: "date"
        case .summary: TomIdentifiers.summary
        case .duration: TomIdentifiers.duration
        case .channel: TomIdentifiers.channel
        case .notes: TomIdentifiers.meetingNotes
        case .cancel: "cancel"
        case .save: TomIdentifiers.meetingSave
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .delete: askDelete()
        case .date: focused = .date
        case .summary:
            focused = .summary
            summarySelection = .whole(summary)
        case .duration:
            focused = .duration
            durationSelection = .whole(durationText)
        case .channel:
            focused = .channel
            channelSelection = .whole(channel)
        case .notes:
            focused = .notes
            notesSelection = .whole(notes)
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif

    /// The sheet reads the meeting's fields on appear rather than being
    /// handed them. A meeting that cannot be read shows nothing to
    /// edit — one published sentence and the sheet closes (the form's
    /// precedent for a failed load).
    private func load() {
        do {
            let meeting = try model.service.getMeeting(id: target.id)
            when = meeting.occurredAt
            summary = meeting.summary
            durationText = meeting.durationMin.map(String.init) ?? ""
            channel = meeting.channel ?? ""
            notes = meeting.otherNotesMd
            summarySelection = .whole(summary)
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    private func askDelete() {
        confirmPresented = true
    }

    /// Guards and all, through `saveMeeting`; only a save
    /// that happened closes the sheet.
    private func save() {
        do {
            if try model.saveMeeting(
                id: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                notes: MeetingNotes(otherNotes: notes),
                occurredAt: when
            ) {
                dismiss()
            }
        } catch {
            model.publish("\(error)")
        }
    }
}

/// The delete confirm — its curly-quoted promise carried verbatim: the
/// meeting goes, its spawned items stay on the person's list. Same walk
/// protocol as every sheet here, parked on Cancel; the success-only hook
/// closes the editor behind it.
@MainActor
private struct MeetingDeleteConfirmView: View {
    private let meetingId: Int64
    private let meetingSummary: String
    private let personName: String
    private let model: AppModel
    private var onDeleted: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedStop: FocusedStop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park above the editor,
    /// release, tick answers — lives in `FocusWalkModifier`.
    @State private var walkedStop: FocusedStop?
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

    private enum FocusedStop: Hashable {
        case cancel, confirm
    }

    init(
        meetingId: Int64,
        meetingSummary: String,
        personName: String,
        model: AppModel,
        onDeleted: @escaping @MainActor () -> Void
    ) {
        self.meetingId = meetingId
        self.meetingSummary = meetingSummary
        self.personName = personName
        self.model = model
        self.onDeleted = onDeleted
    }

    var body: some View {
        ConfirmSheet(
            systemImage: "trash.circle.fill",
            tint: .red,
            title: "Delete this 1:1?",
            message: "“\(meetingSummary)” goes away. Action items it spawned stay on \(personName)’s list."
        ) {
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
                .focused($focusedStop, equals: .cancel)
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete", role: .destructive) {
                    confirm()
                }
                .accessibilityIdentifier(TomIdentifiers.confirmDelete)
                .focused($focusedStop, equals: .confirm)
                .onKeyPress(.return) {
                    confirm()
                    return .handled
                }
            }
        }
        .onAppear {
            focusedStop = .cancel
        }
        #if DEBUG
        // The walk parks on the sheet's first declared stop — the logical
        // twin of the real Cancel focus the line above asks AppKit for.
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    /// The two stops, static and never empty — the archive sheet's walk at
    /// the same two stops.
    private static let walkStops: [FocusedStop] = [.cancel, .confirm]

    private func stopIdentifier(_ stop: FocusedStop) -> String {
        switch stop {
        case .cancel: "cancel"
        case .confirm: TomIdentifiers.confirmDelete
        }
    }

    private func activate(_ stop: FocusedStop) {
        switch stop {
        case .cancel: dismiss()
        case .confirm: confirm()
        }
    }
    #endif

    /// The archive sheet's order: gone first, then the write — and only a
    /// delete that happened closes the editor under it; the error path must
    /// leave it open under a published sentence.
    private func confirm() {
        dismiss()
        do {
            try model.deleteMeeting(id: meetingId)
        } catch {
            model.publish("\(error)")
            return
        }
        onDeleted()
    }
}
