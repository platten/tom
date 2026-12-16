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
/// (optional) with its hint — then the saved note fields under their own
/// titles, each a native markdown editor that styles the words in place as
/// they're typed. Date and time ride one `DatePicker`; no test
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
/// is required" / "Duration must be a number"); their sentences are stored
/// for the sheet to draw in-body — the report banners ride over the window
/// beneath this modal — and only a `true` closes the sheet.
///
/// The note fields are native markdown editors (`MarkdownNoteEditor`), the
/// same surface RecordView's header describes — bounded here at ten lines
/// with the scroll view catching the overflow, and the walk's
/// whole-selection arriving as a one-shot token rather than a selection
/// binding.
///
/// Delete confirms into the same success-only shape as the archive sheet:
/// the confirm dismisses, the delete runs, and only on success does the
/// editor itself close — a failed delete must leave it open under a
/// published sentence.
///
/// The cleanup lives here, on the words themselves: **Polish Wording** is
/// ALWAYS drawn above the note fields (the dead sheet
/// used to hide it on `.deviceNotEligible`;
/// now the grayed button carries its reason sentence beneath it, and
/// availability is rechecked whenever the sheet displays — a model that
/// becomes ready re-enables the button on the next display). The model
/// polishes the opted-in fields' *current* state — neither the recipient nor
/// private notes reach it. Nothing persists until Save; Cancel is the
/// undo. The stale rule carries over from the sheet whole-for-whole: a
/// field edited while the response is in flight keeps the user's words, and
/// the report card says so. The request dies with the sheet. The fields
/// themselves are the review surface for the cleaned words.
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
    /// The validation error from the last save attempt, rendered in-body below
    /// the form — the same reasoning as `polishFeedback`: the report banners
    /// ride over the window *beneath* this modal sheet, so the sheet reads the
    /// model's stored refusal sentence (`lastFormRejection`) and draws it
    /// itself. Editing either guarded field clears it.
    @State private var validationError: String?
    @State private var summarySelection: TextSelection?
    @State private var durationSelection: TextSelection?
    @State private var channelSelection: TextSelection?
    @State private var confirmPresented = false
    @State private var fields: [MeetingField] = []
    /// One-shot whole-selection requests for the note editors — the walk's
    /// `.field` activation, applied as an explicit request rather than a
    /// selection binding replayed on every update.
    @State private var fieldSelectAllTokens: [String: UUID] = [:]

    @FocusState private var focused: Stop?

    /// The note field the walk granted focus to — plain state, not the focus
    /// system's: the editor is an NSViewRepresentable the focus system cannot
    /// reach, and a `@FocusState` write does not re-render a view that reads
    /// it as a plain value. This is what the editor's `isFocused` rides on.
    @State private var fieldFocus: String?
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
    /// the three prose fields, the notes area's cleanup button, the note
    /// fields, then the bottom row's Cancel and Save.
    private enum Stop: Hashable {
        case delete, date, summary, duration, channel
        case polish
        case field(String)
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
            // The cleanup, always drawn — the dead sheet used to hide the
            // button on `.deviceNotEligible`, and its absence was the
            // explanation; now the grayed button carries its reason sentence
            // beneath it, and the sheet's display is the recheck. The answer
            // — the stale rule's card, a failure sentence — renders in-body
            // with the notes controls: the app's report banners ride over
            // the window beneath this modal sheet. Nothing persists until
            // Save; the fields are the review surface, and Cancel is the
            // undo.
            // Keep the cleanup above the note fields so they cannot push
            // the action or its explanation below the opening fold.
            Section {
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
            ForEach($fields, id: \.key) { $field in
                Section(field.noteHeading) {
                    // The native editor, bounded at ten lines with the
                    // scroll view catching the overflow. The walk's
                    // whole-selection arrives as a one-shot token.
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
                        selectAllToken: fieldSelectAllTokens[field.key],
                        minLines: 4,
                        maxLines: 10
                    )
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
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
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

    /// The walk follows the saved field order.
    /// Tab and Shift-Tab walk the same list.
    private var walkStops: [Stop] {
        let leading: [Stop] = [.delete, .date, .summary, .duration, .channel, .polish]
        return leading + fields.map { .field($0.key) } + [.cancel, .save]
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
        case .field(let key): TomIdentifiers.meetingField(key: key)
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
        case .field(let key):
            fieldFocus = key
            // The whole-selection, as an explicit one-shot request: the
            // token changes, the editor selects — no selection binding
            // replays it on every update.
            fieldSelectAllTokens[key] = UUID()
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

    /// A successful polish writes the cleaned words only while the eligible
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
    /// silence — then run the model over eligible fields in their *current* state,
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
        let atRequest = RecapSections(fields: fields)
        guard atRequest.hasContent else { return }
        polishing = true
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
                    now: RecapSections(fields: fields)
                ) {
                    // The fields on screen are the answer: any earlier
                    // feedback is stale beside them.
                    polishFeedback = nil
                    for index in fields.indices where fields[index].email {
                        if let value = cleaned.fields.first(where: { $0.key == fields[index].key })?.value {
                            fields[index].value = value
                        }
                    }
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
            fields = meeting.fields
            summarySelection = .whole(summary)
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    private func askDelete() {
        confirmPresented = true
    }

    /// Guards and all, through `saveMeeting`; only a save that happened
    /// closes the sheet — a refusal's sentence is stored by the model and
    /// drawn in-body, the published banners riding beneath this modal.
    private func save() {
        do {
            if try model.saveMeeting(
                id: target.id,
                summary: summary,
                durationText: durationText,
                channel: channel,
                fieldValues: Dictionary(fields.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first }),
                occurredAt: when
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
