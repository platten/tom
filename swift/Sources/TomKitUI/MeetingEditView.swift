import SwiftUI
import TomKit

/// Which meeting the editor opens, reduced to what its title needs — the
/// meeting itself is loaded on appear (`MeetingEditView` reads, then edits;
/// live's pushed screen was handed the whole `Meeting`, and the store holds
/// no stale copy worth threading through the sheet).
@MainActor
struct MeetingEditTarget: Identifiable {
    let id: Int64
    let personName: String
}

/// The meeting editor — `meeting_edit_screen.dart` ported as a sheet over the
/// detail (Ruling I): titled "1:1 with {name}", a delete in the title row
/// asking through its own confirm, and the four fields Dart labelled verbatim
/// — Summary, Duration (minutes), Channel (optional) with its hint, and the
/// Markdown notes under their "What did you talk about?" header. The date
/// picker replaces live's pick-date/pick-time buttons with a `DatePicker`
/// (no drivable channel existed for the button pair — Ruling C's reasoning
/// about pickers applies, and no test moves the date; the ledger owns this).
///
/// Save is the sheet's `defaultAction` ("Save changes") *and* the three
/// single-line fields carry `onSubmit { save() }` — the Task 11 RED showed a
/// Return typed into this sheet's plain-style summary field never reached
/// the default button (the sheet stayed open under the walk, while the item
/// editor's rounded-border field routed the same keystroke fine). The
/// field-level handler is the reliable half; `defaultAction` keeps the
/// prominent-button's keyboard meaning and its routing where it works. The
/// summary field opens focused with its text selected (Ruling D), so a typed
/// rename replaces. `AppModel.saveMeeting` re-runs live's guards ("A summary
/// is required" / "Duration must be a number") and only a `true` closes the
/// sheet.
///
/// Delete confirms into the same success-only shape as the archive sheet:
/// the confirm dismisses, the delete runs, and only on success does the
/// editor itself close — live popped the editor with `true` after deleting,
/// and a failed delete left it open under a published sentence.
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
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("1:1 with \(target.personName)")
                    .font(.headline)
                Spacer()
                Button {
                    askDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete meeting")
                .accessibilityIdentifier(TomIdentifiers.delete)
                .focused($focused, equals: .delete)
                .onKeyPress(.return) {
                    askDelete()
                    return .handled
                }
            }
            #if DEBUG
            // The one-visible-report rule reaches one level deeper than the
            // panes: while *this* sheet's confirm is up, its report hides and
            // the confirm's speaks — two reports on screen would leave a
            // walk-reading test polling whichever match lands first.
            if !confirmPresented {
                Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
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
                .lineLimit(4...10)
                .accessibilityIdentifier(TomIdentifiers.meetingNotes)
                .focused($focused, equals: .notes)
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
                    Label("Save changes", systemImage: "checkmark")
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
            // Real focus for the typing channels first (the granted focus
            // selects, Ruling D), then the logical walk parks on the first
            // declared stop like every sheet here.
            focused = .summary
            #if DEBUG
            walkedStop = .delete
            focusToken = model.claimTestFocus()
            #endif
            load()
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
    private func advanceWalk() {
        let stops: [Stop] = [.delete, .date, .summary, .duration, .channel, .notes, .cancel, .save]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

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

    private func activateWalked() {
        switch walkedStop {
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
        case nil: break
        }
    }
    #endif

    /// Live handed the pushed screen the meeting's fields; here the sheet
    /// reads them on appear. A meeting that cannot be read shows nothing to
    /// edit — one published sentence and the sheet closes (the form's
    /// precedent for a failed load).
    private func load() {
        do {
            let meeting = try model.service.getMeeting(id: target.id)
            when = meeting.occurredAt
            summary = meeting.summary
            durationText = meeting.durationMin.map(String.init) ?? ""
            channel = meeting.channel ?? ""
            notes = meeting.notesMd
            summarySelection = .whole(summary)
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    private func askDelete() {
        confirmPresented = true
    }

    /// Live's `_save`: guards and all, through `saveMeeting`; only a save
    /// that happened closes the sheet.
    private func save() {
        do {
            if try model.saveMeeting(
                id: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                notes: notes,
                occurredAt: when
            ) {
                dismiss()
            }
        } catch {
            model.publish("\(error)")
        }
    }
}

/// The delete confirm — the dialog `meeting_edit_screen.dart`'s `_delete`
/// asked through, its curly-quoted promise carried verbatim: the meeting
/// goes, its spawned items stay on the person's list. Same walk protocol as
/// every sheet here, parked on Cancel; the success-only hook closes the
/// editor behind it (live popped the editor with `true` after deleting).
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
    @State private var focusToken: UUID?
    @State private var walkedStop: FocusedStop?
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
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete this 1:1?")
                .font(.headline)
            Text("“\(meetingSummary)” goes away. Action items it spawned stay on \(personName)’s list.")
                .foregroundStyle(.secondary)
            #if DEBUG
            Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.focusReport)
            #endif
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focusedStop, equals: .cancel)
                Spacer()
                Button("Delete") {
                    confirm()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(TomIdentifiers.confirmDelete)
                .focused($focusedStop, equals: .confirm)
                .onKeyPress(.return) {
                    confirm()
                    return .handled
                }
            }
        }
        .padding()
        .frame(width: 320)
        .onAppear {
            focusedStop = .cancel
            #if DEBUG
            walkedStop = .cancel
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
        let stops: [FocusedStop] = [.cancel, .confirm]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: FocusedStop) -> String {
        switch stop {
        case .cancel: "cancel"
        case .confirm: TomIdentifiers.confirmDelete
        }
    }

    private func activateWalked() {
        switch walkedStop {
        case .cancel: dismiss()
        case .confirm: confirm()
        case nil: break
        }
    }
    #endif

    /// The archive sheet's order: gone first, then the write — and only a
    /// delete that happened closes the editor under it, because live's
    /// error path left the editor open under a `showError`.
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
