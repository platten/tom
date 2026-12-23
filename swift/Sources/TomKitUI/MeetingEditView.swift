import SwiftUI
import TomKit

/// Which meeting the editor opens, reduced to what its title needs — the
/// meeting itself is loaded on appear (`MeetingEditView` reads, then edits;
/// the store holds no stale copy worth threading through the sheet).
/// `personEmail` rides for the *viewer's* email row, which prefills the
/// compose To with it; the editor never reads it.
@MainActor
struct MeetingEditTarget: Identifiable {
    let id: Int64
    let personName: String
    let personEmail: String?
}

/// The meeting editor, a sheet over the detail (Ruling I): titled "1:1 with
/// {name}", a delete in the title row asking through its own confirm, and
/// the form fields labelled verbatim — Summary, Duration (minutes), Channel
/// (optional) with its hint — then the four note fields under their verbatim
/// titles (Roses, Thorns, Help Needed, Other Notes) with an Edit | Preview
/// segmented control above them: Edit shows the four multi-line text
/// fields, Preview renders them as markdown in place — the sheet's height
/// stays put either way. Date and time ride one `DatePicker`; no test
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
/// The four note fields take a typed Return as a newline
/// (`ReturnInsertsNewLine`): the commit it intercepts re-armed the field
/// with everything selected and swallowed the second line — the same
/// finding RecordView's header tells, the same fix on the same wiring.
///
/// Delete confirms into the same success-only shape as the archive sheet:
/// the confirm dismisses, the delete runs, and only on success does the
/// editor itself close — a failed delete must leave it open under a
/// published sentence.
///
/// The cleanup lives here, on the words themselves: **Polish Wording** is
/// ALWAYS drawn with Edit | Preview above the note fields (the dead sheet
/// used to hide it on `.deviceNotEligible`;
/// now the grayed button carries its reason sentence beneath it, and
/// availability is rechecked whenever the sheet displays — a model that
/// becomes ready re-enables the button on the next display). The model
/// polishes the three fields' *current* state — the recipient never reaches
/// it, Other Notes never does — and the response writes the cleaned words
/// into the three editor fields. Nothing persists until Save; Cancel is the
/// undo. The stale rule carries over from the sheet whole-for-whole: a
/// field edited while the response is in flight keeps the user's words, and
/// the report card says so. The request dies with the sheet. The
/// Edit | Preview toggle is the review surface for the cleaned words.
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
    @State private var roses = ""
    @State private var thorns = ""
    @State private var helpNeeded = ""
    @State private var notes = ""
    /// The notes area's Edit | Preview mode — sheet-local, and the Preview
    /// replaces the fields *in place* so the sheet's height never jumps.
    @State private var previewing = false
    /// The running polish request, tracked so the sheet's lifetime owns it —
    /// a late answer must never write over another screen.
    @State private var polishTask: Task<Void, Never>?
    @State private var polishing = false
    /// Read fresh whenever the sheet displays — the button's availability
    /// is the display's business, and `.modelNotReady` flips at runtime.
    @State private var polishAvailability: NotesPolishAvailability = .available
    /// The cleanup's answer while the sheet stays open — the stale rule's
    /// card, a failure sentence. Rendered in-body beside the button: the
    /// app's report banners float over the window *beneath* this modal
    /// sheet. nil shows nothing; a polish that lands writes the fields and
    /// clears it — the fields are the answer.
    @State private var polishFeedback: String?
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var rosesSelection: TextSelection?
    @State private var thornsSelection: TextSelection?
    @State private var helpNeededSelection: TextSelection?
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
    /// the three prose fields, the notes area's Edit | Preview toggle and
    /// cleanup button, the four note fields, then the bottom row's Cancel
    /// and Save.
    private enum Stop: Hashable {
        case delete, date, summary, duration, channel
        case previewToggle, polish, roses, thorns, help, notes
        case cancel, save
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
            // The cleanup, always drawn — the dead sheet used to hide the
            // button on `.deviceNotEligible`, and its absence was the
            // explanation; now the grayed button carries its reason sentence
            // beneath it, and the sheet's display is the recheck. The answer
            // — the stale rule's card, a failure sentence — renders in-body
            // with the notes controls: the app's report banners ride over
            // the window beneath this modal sheet. Nothing persists until
            // Save; Edit | Preview is the review surface, and Cancel is the
            // undo.
            // Keep the cleanup with the toggle so the note fields cannot
            // push the action or its explanation below the opening fold.
            Section {
                Picker("Notes", selection: $previewing) {
                    Text("Edit").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .focused($focused, equals: .previewToggle)
                VStack(alignment: .leading, spacing: 6) {
                    Button("Polish Wording") { polish() }
                        .buttonStyle(.borderless)
                        .disabled(polishing || polishAvailability != .available)
                        .accessibilityIdentifier(TomIdentifiers.meetingEditPolish)
                        .focused($focused, equals: .polish)
                    if polishAvailability != .available,
                       let caption = Self.polishUnavailableCaption(polishAvailability) {
                        Text(caption)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let polishFeedback {
                        Text(polishFeedback)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if previewing {
                notesPreview
            } else {
                Section("Roses (wins, things going well)") {
                    TextField("Roses", text: $roses, selection: $rosesSelection, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(4...10)
                        .accessibilityIdentifier(TomIdentifiers.meetingRoses)
                        .focused($focused, equals: .roses)
                        .returnInsertsNewLine(text: $roses, selection: $rosesSelection)
                }
                Section("Thorns (challenges, frustrations, blockers)") {
                    TextField("Thorns", text: $thorns, selection: $thornsSelection, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(4...10)
                        .accessibilityIdentifier(TomIdentifiers.meetingThorns)
                        .focused($focused, equals: .thorns)
                        .returnInsertsNewLine(text: $thorns, selection: $thornsSelection)
                }
                Section("Help Needed (support requested)") {
                    TextField(
                        "Help Needed", text: $helpNeeded,
                        selection: $helpNeededSelection, axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(4...10)
                    .accessibilityIdentifier(TomIdentifiers.meetingHelpNeeded)
                    .focused($focused, equals: .help)
                    .returnInsertsNewLine(text: $helpNeeded, selection: $helpNeededSelection)
                }
                Section("Other Notes") {
                    TextField("Other Notes", text: $notes, selection: $notesSelection, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(4...10)
                        .accessibilityIdentifier(TomIdentifiers.meetingNotes)
                        .focused($focused, equals: .notes)
                        .returnInsertsNewLine(text: $notes, selection: $notesSelection)
                }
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
            // chain, like every sheet here. The cleanup's availability is
            // rechecked on every display: a model that became ready
            // re-enables the button here; a tap re-reads and stores the
            // fresh read too, so a rejection is witnessed on screen
            // (`polish()`).
            focused = .summary
            polishAvailability = model.notesPolisher.availability
            load()
        }
        .onDisappear {
            // The sheet's lifetime owns the running request: leaving cancels
            // it, and a cancelled request answers nothing — neither the
            // fields nor a report — so a late answer never lands on the
            // screen beneath.
            polishTask?.cancel()
            polishTask = nil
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

    /// The Preview's body: each note field's markdown rendered, empty ones
    /// hidden. All four empty draws the viewer's quiet line rather than an
    /// empty box — the same words, so the two surfaces agree.
    @ViewBuilder
    private var notesPreview: some View {
        if !roses.isEmpty {
            Section("Roses (wins, things going well)") {
                MarkdownText(roses)
            }
        }
        if !thorns.isEmpty {
            Section("Thorns (challenges, frustrations, blockers)") {
                MarkdownText(thorns)
            }
        }
        if !helpNeeded.isEmpty {
            Section("Help Needed (support requested)") {
                MarkdownText(helpNeeded)
            }
        }
        if !notes.isEmpty {
            Section("Other Notes") {
                MarkdownText(notes)
            }
        }
        if roses.isEmpty && thorns.isEmpty && helpNeeded.isEmpty && notes.isEmpty {
            Section {
                Text("No notes recorded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    #if DEBUG
    /// The walk's stops, in body order — delete, date, the three prose
    /// fields, the toggle, the cleanup button, the four note fields, and
    /// the bottom row's two buttons; static and never empty.
    private static let walkStops: [Stop] = [
        .delete, .date, .summary, .duration, .channel,
        .previewToggle, .polish, .roses, .thorns, .help, .notes, .cancel, .save,
    ]

    /// The date stop reports as "date" — the New sibling of the sheets'
    /// "cancel" convention: no identifier lives on a `DatePicker`, and no
    /// test walks toward it. The toggle reports as "preview-toggle" the same
    /// way: a control whose words are its own report.
    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .delete: TomIdentifiers.delete
        case .date: "date"
        case .summary: TomIdentifiers.summary
        case .duration: TomIdentifiers.duration
        case .channel: TomIdentifiers.channel
        case .previewToggle: "preview-toggle"
        case .roses: TomIdentifiers.meetingRoses
        case .thorns: TomIdentifiers.meetingThorns
        case .help: TomIdentifiers.meetingHelpNeeded
        case .notes: TomIdentifiers.meetingNotes
        case .polish: TomIdentifiers.meetingEditPolish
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
        case .previewToggle: previewing.toggle()
        case .roses:
            focused = .roses
            rosesSelection = .whole(roses)
        case .thorns:
            focused = .thorns
            thornsSelection = .whole(thorns)
        case .help:
            focused = .help
            helpNeededSelection = .whole(helpNeeded)
        case .notes:
            focused = .notes
            notesSelection = .whole(notes)
        case .polish: polish()
        case .cancel: dismiss()
        case .save: save()
        }
    }
    #endif

    // MARK: - The pinned statics (RecapExposureRulesTests)

    /// Said when a polish succeeded but the writer edited a field while the
    /// response was in flight: the cleaned words do not land over the newer
    /// words, and the card says so.
    static let staleReport = "Wording cleaned — your edits were kept."

    /// A successful polish writes the cleaned words only while all three
    /// fields at request time and the fields now are the same strings — the
    /// writer touched nothing since. The stale rule carries over from the
    /// dead sheet whole-for-whole: an edited field keeps the user's words,
    /// and the report card speaks.
    static func polishReplacesFields(
        atRequest: RecapSections, now: RecapSections
    ) -> Bool {
        atRequest == now
    }

    /// Whether a polish request may still answer. The sheet's dismissal
    /// cancels the running request, and a cancelled one answers nothing —
    /// neither the fields nor a report — so a late answer never lands on the
    /// screen beneath.
    static func polishRequestIsLive(cancelled: Bool) -> Bool { !cancelled }

    /// The caption under the grayed Polish Wording button — the reason the
    /// model cannot clean up right now. The button is always drawn (the
    /// dead sheet hid it on `.deviceNotEligible`; its absence is no longer
    /// the explanation), so every unavailable case answers with a sentence.
    /// The sentence's home stays the polisher's: `.appleIntelligenceNotEnabled`
    /// and `.modelNotReady` answer with `notesPolishUnavailableSentence`
    /// directly; `.deviceNotEligible` — where the polisher answers nil,
    /// because the dead sheet explained itself by hiding the button — borrows
    /// the toggle-off case's sentence: same advice, same bytes, one home.
    static func polishUnavailableCaption(_ availability: NotesPolishAvailability) -> String? {
        switch availability {
        case .available:
            return nil
        case .deviceNotEligible:
            return notesPolishUnavailableSentence(.appleIntelligenceNotEnabled)
        case .appleIntelligenceNotEnabled, .modelNotReady:
            return notesPolishUnavailableSentence(availability)
        }
    }

    /// Polish: recheck availability — the display is the recheck, but the
    /// walk activates the action directly and the flag may have gone stale;
    /// the fresh read is *stored* before the guard, so a rejection updates
    /// the button's own state (grayed, captioned) instead of passing in
    /// silence — then run the model over the three fields' *current* state,
    /// and let `polishReplacesFields` decide whether the cleaned words may
    /// land. No automatic retries, either way.
    ///
    /// The request is tied to the sheet's lifetime: dismissal cancels it,
    /// and a cancelled request answers nothing — neither the fields nor a
    /// report — so a late answer never lands on the screen beneath
    /// (`onDisappear`). The busy guard lives here and not only on the
    /// button, because the debug walk activates the stop's action directly
    /// and would otherwise start overlapping requests.
    private func polish() {
        guard !polishing else { return }
        let availability = model.notesPolisher.availability
        // Store the fresh read before the guard. If availability dropped
        // after the sheet was presented, the cached state that drives the
        // button is stale: saving it now disables the button and draws its
        // caption, so the rejection is witnessed on screen instead of a
        // silent no-op. The `.onAppear` recheck stays for buttons already
        // disabled.
        polishAvailability = availability
        guard availability == .available else { return }
        polishing = true
        let atRequest = RecapSections(roses: roses, thorns: thorns, helpNeeded: helpNeeded)
        polishTask = Task { @MainActor in
            defer {
                polishing = false
                polishTask = nil
            }
            do {
                let cleaned = try await model.notesPolisher.polish(atRequest)
                guard Self.polishRequestIsLive(cancelled: Task.isCancelled) else { return }
                if Self.polishReplacesFields(
                    atRequest: atRequest,
                    now: RecapSections(roses: roses, thorns: thorns, helpNeeded: helpNeeded)
                ) {
                    // The fields on screen are the answer: any earlier
                    // feedback is stale beside them.
                    polishFeedback = nil
                    roses = cleaned.roses
                    thorns = cleaned.thorns
                    helpNeeded = cleaned.helpNeeded
                } else {
                    polishFeedback = Self.staleReport
                }
            } catch {
                guard Self.polishRequestIsLive(cancelled: Task.isCancelled) else { return }
                let failure = (error as? NotesPolishError).map(notesPolishFailureSentence)
                    ?? notesPolishFailureSentence(.failed)
                polishFeedback = failure
            }
        }
    }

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
            roses = meeting.fieldValue("roses")
            thorns = meeting.fieldValue("thorns")
            helpNeeded = meeting.fieldValue("help_needed")
            notes = meeting.fieldValue("other_notes")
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
                notes: MeetingNotes(
                    roses: roses,
                    thorns: thorns,
                    helpNeeded: helpNeeded,
                    otherNotes: notes
                ),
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
