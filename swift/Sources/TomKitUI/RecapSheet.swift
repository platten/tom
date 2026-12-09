import AppKit
import SwiftUI
import TomKit

/// Which meeting the recap sheet opens for — the id the meeting is read by,
/// plus the name and email its title and recipient prefill need (the caller
/// already holds the person, so nothing reloads here; `RecordTarget`'s shape).
@MainActor
struct RecapTarget: Identifiable {
    let id: Int64
    let personName: String
    let personEmail: String?
}

/// The recap sheet, a sheet over the person detail: the meeting's three note
/// fields assembled into an *editable* email draft — recipient, subject and
/// body — with three doors beneath it.
///
/// The discipline that shapes every button: **the body is never the polish's
/// input**. A polish always cleans the *stored* note fields and re-renders the
/// body from the result — but only when the writer has not touched the body
/// since the request went out (`polishReplacesBody`); an edited body keeps the
/// writer's words and the sheet says "Wording cleaned — your edits were kept."
/// That is why the request snapshots the body it asked about, and why the
/// model's input is `meeting`'s stored fields, never the draft text.
///
/// **Open Email Draft** (not "Send") because `NSSharingService.composeEmail`
/// hands the draft to the mail app to finish — TOM never claims the send. A
/// recipient that trims to nothing is no recipient: the failed-open report,
/// the sheet stays, and Copy Recap is the named way around it. One attempt at
/// a time, and the attempt carries a snapshot of the draft it hands over: a
/// success that lands after newer edits keeps the sheet and says so, because
/// dismissing would discard the writer's newer words and the mail app already
/// has the older ones. The sheet's lifetime owns the hand-off too: leaving
/// invalidates it and releases its captures, so a late answer — or a missing
/// one — writes, publishes, and dismisses nothing over the screen beneath.
///
/// **Copy Recap** consults nothing but the pasteboard — the model and the mail
/// client are never asked, so the words on screen are exactly what gets copied.
///
/// **The sheet answers inside itself.** The sentences it owes while it stays
/// open — a blocked activation, a kept edit, a copy, a failed polish — render
/// in its own feedback line: the app's report banners float over the window
/// *beneath* the modal sheet, hidden by the very sheet that owes them. Only
/// the two sentences that accompany a dismissal (the unreadable meeting, the
/// opened draft) publish to the shell's queue, where the banner is visible
/// once the sheet is gone.
///
/// Debug walk: stops `[recipient, subject, body, polish, email, copy, done]`,
/// parked on its first; field stops park focus and select their whole text,
/// button stops activate their action — `MeetingView`'s exact claim protocol.
@MainActor
struct RecapSheet: View {
    private let target: RecapTarget
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    /// The loaded meeting — kept because the polish's input is always the
    /// *stored* fields, never the draft the writer edits below.
    @State private var meeting: Meeting?
    @State private var recipient = ""
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var recipientSelection: TextSelection?
    @State private var subjectSelection: TextSelection?
    @State private var bodySelection: TextSelection?
    @State private var polishing = false
    /// The running polish request, tracked so the sheet's dismissal can
    /// cancel it — a late result must never write over another screen.
    @State private var polishTask: Task<Void, Never>?
    /// Read fresh on appear — the Polish button hides entirely on
    /// `.deviceNotEligible`, and every tap rechecks the rest.
    @State private var polishAvailability: NotesPolishAvailability = .available
    /// The sheet's own feedback line: what a door answers while the sheet
    /// stays open — a blocked activation, a kept edit, a copy, a failed
    /// polish. Rendered inside the sheet because the app's report banners
    /// float over the window beneath the modal sheet, hidden by the very
    /// sheet that owes them. nil shows nothing; a polish that re-renders the
    /// body clears it — the success speaks for itself.
    @State private var sheetFeedback: String?
    /// The compose hand-off's delegate, retained for the hand-off's length —
    /// and while it is non-nil an attempt is pending: the Open Email Draft
    /// button disables on it and `openEmail()` ignores a second activation,
    /// so one attempt is in flight at a time and a second tap cannot replace
    /// the retained delegate mid-flight. The service's `delegate` is weak;
    /// the hand-off retains the service so it cannot die mid-flight. The
    /// hand-off answers once — its first callback claims it and releases
    /// both captures — and the sheet's disappearance invalidates it, so a
    /// late answer after Done publishes and dismisses nothing.
    @State private var composeHandoff: ComposeHandoff?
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

    /// The walk's stops in body order, static and never empty: the three
    /// fields, then the four doors.
    private enum Stop: Hashable {
        case recipient, subject, body, polish, email, copy, done
    }

    init(target: RecapTarget, model: AppModel) {
        self.target = target
        self.model = model
    }

    // MARK: - The pinned statics (RecapSheetRulesTests)

    /// Said when a polish succeeded but the writer's edits are newer than
    /// the request: the cleaned fields landed, the edited body did not.
    static let staleReport = "Wording cleaned — your edits were kept."
    static let emailFailedReport = "The email draft could not be opened — Copy Recap is one tap away."
    static let emailOpenedReport = "The recap draft opened in your mail app."
    /// Said when the hand-off succeeded but the writer edited the draft while
    /// the mail app was opening: the mail app has the earlier wording, and
    /// dismissing would have discarded the newer one — so the sheet stays and
    /// a second tap hands the new words over.
    static let emailStaleReport = "The email draft opened with your earlier wording — your edits are kept."
    static let copiedReport = "Copied"

    /// A successful polish replaces the body only when the body at request
    /// and the body now are the same string — the writer touched nothing
    /// since.
    static func polishReplacesBody(bodyAtRequest: String?, bodyNow: String) -> Bool {
        bodyAtRequest == Optional(bodyNow)
    }

    /// A blocked compose activation's answer: the guidance the sheet renders
    /// inside it — the failed-open sentence, the sheet's own answer where
    /// the app's report banners would be hidden beneath the modal — and the
    /// draft handed back exactly as it was given. A recipient that trims to
    /// nothing is the block: the hand-off never reaches the mail app (so
    /// this fact needs no Mail to test), the sheet keeps the writer's draft,
    /// and the guidance is the only thing the blocked path writes.
    static func blockedActivation(
        recipient raw: String, draft: RecapDraft?
    ) -> (guidance: String?, draft: RecapDraft?) {
        (emailRecipient(raw) == nil ? emailFailedReport : nil, draft)
    }

    /// The recipient trimmed; blank is no recipient at all.
    static func emailRecipient(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a polish request may still answer. The sheet's dismissal
    /// cancels the running request, and a cancelled one answers nothing —
    /// neither the body nor a report — so a late answer never lands on the
    /// screen beneath (Done and the email hand-off both dismiss while the
    /// model may still be thinking).
    static func polishRequestIsLive(cancelled: Bool) -> Bool { !cancelled }

    /// The body field's label — the heading drawn above it and the field's
    /// own accessibility label, one string so the screen and assistive
    /// technology say the same words (`TextField("")` vends no value of its
    /// own).
    static let emailBodyLabel = "Email body"

    /// A compose success dismisses only while the live draft still equals the
    /// snapshot the hand-off carried: the mail app has the snapshot's words,
    /// and a dismissal would discard any newer ones. A changed draft keeps the
    /// sheet, and its newer words.
    static func emailDraftIsCurrent(
        _ snapshot: ComposeSnapshot, recipient: String, subject: String, body: String
    ) -> Bool {
        snapshot == ComposeSnapshot(recipient: recipient, subject: subject, body: body)
    }

    var body: some View {
        FormSheet(title: "Recap — 1:1 with \(target.personName)") {
            if let sheetFeedback {
                // The sheet's own feedback line — the sentences it owes
                // while it stays open, rendered where the modal cannot hide
                // them (the shell's banners float beneath it).
                Section {
                    Text(sheetFeedback)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("Recipient", text: $recipient, selection: $recipientSelection)
                    .accessibilityIdentifier(TomIdentifiers.recapRecipient)
                    .focused($focused, equals: .recipient)
                TextField("Subject", text: $subject, selection: $subjectSelection)
                    .accessibilityIdentifier(TomIdentifiers.recapSubject)
                    .focused($focused, equals: .subject)
                // The body field's heading, `MeetingView`'s pattern — a
                // `SectionHeader` text rather than a `Section(…)` form header,
                // which vends no accessibility value on macOS (TomStyle's
                // recorded finding).
                SectionHeader(Self.emailBodyLabel)
                TextField("", text: $bodyText, selection: $bodySelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(10...)
                    .accessibilityLabel(Self.emailBodyLabel)
                    .accessibilityIdentifier(TomIdentifiers.recapBody)
                    .focused($focused, equals: .body)
                    .returnInsertsNewLine(text: $bodyText, selection: $bodySelection)
            }
            Section {
                HStack {
                    if polishAvailability != .deviceNotEligible {
                        Button("Polish Wording") { polish() }
                            .buttonStyle(.borderless)
                            .disabled(polishing)
                            .accessibilityIdentifier(TomIdentifiers.recapPolish)
                            .focused($focused, equals: .polish)
                    }
                    Button("Open Email Draft") { openEmail() }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.defaultAction)
                        .disabled(composeHandoff != nil)
                        .accessibilityIdentifier(TomIdentifiers.recapEmail)
                        .focused($focused, equals: .email)
                    Button("Copy Recap") { copyRecap() }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(TomIdentifiers.recapCopy)
                        .focused($focused, equals: .copy)
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(TomIdentifiers.recapDone)
                        .focused($focused, equals: .done)
                    Spacer()
                }
            }
        } hidden: {
            #if DEBUG
            // Nothing stacks above this sheet — the editor and viewer are
            // presented only after this one has gone — so its report is
            // simply on while it is open, `MeetingView`'s exact pattern.
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .onAppear {
            // Real focus for the typing channels parks on the body — the
            // draft's editable heart — while the walk's park on its first
            // declared stop and its claim follow beside them, through
            // `FocusWalkModifier` on this chain, like every sheet here.
            focused = .body
            polishAvailability = model.notesPolisher.availability
            load()
        }
        .onDisappear {
            // The sheet's lifetime owns both in-flight things: leaving
            // cancels the polish request, and invalidates the compose
            // hand-off — its callbacks capture the sheet's draft state, and
            // a late answer after Done must neither write the body, publish
            // a report, nor dismiss over the screen beneath. Releasing the
            // hand-off here lets its captures go with it.
            polishTask?.cancel()
            composeHandoff?.invalidate()
            composeHandoff = nil
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    private static let walkStops: [Stop] = [.recipient, .subject, .body, .polish, .email, .copy, .done]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .recipient: TomIdentifiers.recapRecipient
        case .subject: TomIdentifiers.recapSubject
        case .body: TomIdentifiers.recapBody
        case .polish: TomIdentifiers.recapPolish
        case .email: TomIdentifiers.recapEmail
        case .copy: TomIdentifiers.recapCopy
        case .done: TomIdentifiers.recapDone
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .recipient:
            focused = .recipient
            recipientSelection = .whole(recipient)
        case .subject:
            focused = .subject
            subjectSelection = .whole(subject)
        case .body:
            focused = .body
            bodySelection = .whole(bodyText)
        case .polish: polish()
        case .email: openEmail()
        case .copy: copyRecap()
        case .done: dismiss()
        }
    }
    #endif

    /// The sheet reads the meeting's fields on appear rather than being
    /// handed them; a meeting that cannot be read closes the sheet under one
    /// published sentence — the viewer's load failure line.
    private func load() {
        do {
            let meeting = try model.service.getMeeting(id: target.id)
            self.meeting = meeting
            recipient = target.personEmail ?? ""
            if let draft = makeRecapDraft(
                roses: meeting.rosesMd,
                thorns: meeting.thornsMd,
                helpNeeded: meeting.helpNeededMd,
                personName: target.personName,
                occurredAt: meeting.occurredAt
            ) {
                subject = draft.subject
                bodyText = draft.body
            }
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    /// Polish: recheck availability per tap (`.modelNotReady` flips at
    /// runtime), then run the model over the *stored* fields — never the
    /// body — and let `polishReplacesBody` decide whether the cleaned fields
    /// may re-render the draft. No automatic retries, either way.
    ///
    /// The request is tied to the sheet's lifetime: dismissal cancels it, and
    /// a cancelled request answers nothing — neither the body nor a report —
    /// so a late answer never lands on the screen beneath (`onDisappear`).
    /// The busy guard lives here and not only on the button, because the
    /// debug walk activates the stop's action directly and would otherwise
    /// start overlapping requests.
    private func polish() {
        guard let meeting else { return }
        guard !polishing else { return }
        let availability = model.notesPolisher.availability
        guard availability == .available else {
            if let sentence = notesPolishUnavailableSentence(availability) {
                sheetFeedback = sentence
            }
            return
        }
        polishing = true
        let bodyAtRequest = bodyText
        polishTask = Task { @MainActor in
            defer {
                polishing = false
                polishTask = nil
            }
            do {
                let cleaned = try await model.notesPolisher.polish(RecapSections(
                    roses: meeting.rosesMd,
                    thorns: meeting.thornsMd,
                    helpNeeded: meeting.helpNeededMd
                ))
                guard RecapSheet.polishRequestIsLive(cancelled: Task.isCancelled) else { return }
                if RecapSheet.polishReplacesBody(bodyAtRequest: bodyAtRequest, bodyNow: bodyText) {
                    // The success speaks for itself: the body on screen is
                    // the answer, and any earlier feedback is stale beside
                    // it.
                    sheetFeedback = nil
                    bodyText = recapBody(
                        roses: cleaned.roses, thorns: cleaned.thorns, helpNeeded: cleaned.helpNeeded)
                } else {
                    sheetFeedback = Self.staleReport
                }
            } catch {
                guard RecapSheet.polishRequestIsLive(cancelled: Task.isCancelled) else { return }
                let failure = (error as? NotesPolishError).map(notesPolishFailureSentence)
                    ?? notesPolishFailureSentence(.failed)
                sheetFeedback = failure
            }
        }
    }

    /// The compose hand-off: three ways to fail — a recipient that trims to
    /// nothing, a missing sharing service, and the service's own preflight
    /// answer to the exact payload — and all three are the same report, with
    /// the sheet kept and Copy Recap one tap away.
    ///
    /// `perform(withItems:)` answers no Bool (the brief's "verify at build"
    /// landed here: `performWithItems:` is void), so the delegate is the
    /// service's only signal: `didShareItems` is the hand-off completing —
    /// for composeEmail, the draft opened in the mail app — and
    /// `didFailToShareItems` the hand-off failing, which keeps the sheet and
    /// the draft. The send itself belongs to the mail app.
    ///
    /// One attempt at a time: while a hand-off is out the button is disabled
    /// and this guard answers the walk's direct activation — a second attempt
    /// would replace the retained delegate mid-flight. The attempt carries a
    /// snapshot of the draft, and the fields stay editable while the mail app
    /// is opening: a success dismisses only while the live draft still equals
    /// that snapshot (`emailDraftIsCurrent`), because the mail app has the
    /// snapshot's words and a dismissal would discard any newer ones — a
    /// changed draft keeps the sheet and says so.
    private func openEmail() {
        guard composeHandoff == nil else { return }
        guard let recipientAddress = Self.emailRecipient(recipient) else {
            // The blocked activation: the guidance renders inside the sheet
            // (the banners float beneath the modal), and the draft — every
            // field of it — stays exactly as the writer left it: the blocked
            // path hands no draft over, and rewrites nothing.
            sheetFeedback = Self.blockedActivation(recipient: recipient, draft: nil).guidance
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else {
            sheetFeedback = Self.emailFailedReport
            return
        }
        service.subject = subject
        service.recipients = [recipientAddress]
        let items = [NSItemProvider(object: bodyText as NSString)]
        guard service.canPerform(withItems: items) else {
            sheetFeedback = Self.emailFailedReport
            return
        }
        let snapshot = ComposeSnapshot(recipient: recipient, subject: subject, body: bodyText)
        let handoff = ComposeHandoff(service: service)
        handoff.onShare = {
            composeHandoff = nil
            if RecapSheet.emailDraftIsCurrent(
                snapshot, recipient: recipient, subject: subject, body: bodyText
            ) {
                // The one sentence that accompanies the dismissal: the
                // sheet is gone when it lands, and the shell's banner is
                // the visible surface then.
                model.publish(Self.emailOpenedReport)
                dismiss()
            } else {
                sheetFeedback = Self.emailStaleReport
            }
        }
        handoff.onFail = {
            composeHandoff = nil
            sheetFeedback = Self.emailFailedReport
        }
        composeHandoff = handoff
        service.delegate = handoff
        service.perform(withItems: items)
    }

    /// The pasteboard and nothing else — the words on screen are exactly
    /// what gets copied, and neither the model nor the mail client is asked.
    /// The confirmation renders inside the sheet: the sheet stays open, and
    /// the shell's banners float beneath it.
    private func copyRecap() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(bodyText, forType: .string)
        sheetFeedback = Self.copiedReport
    }
}

/// The draft as it stood when a compose hand-off went out — the three fields
/// exactly as the mail app received them. A value, not the sheet's state:
/// the fields stay editable while the hand-off is out, and the success path
/// compares the live draft against this before dismissing.
struct ComposeSnapshot: Equatable {
    let recipient: String
    let subject: String
    let body: String
}

/// The compose hand-off's delegate: `perform(withItems:)` answers no Bool,
/// so these two callbacks are the service's only signal about the hand-off —
/// `didShareItems` the draft opened in the mail app, `didFailToShareItems`
/// it could not, and the sheet keeps the draft either way until told
/// otherwise. It retains the service (the service's `delegate` is weak), so
/// the hand-off cannot die mid-flight; the sheet retains it for the
/// hand-off's length.
///
/// One-shot: the first callback to arrive claims the hand-off, releases both
/// captures, and answers — the second signal on the same attempt is silence.
/// And the sheet's disappearance calls `invalidate()`: the attempt is over,
/// the captures (which hold the sheet's draft state) go, and whatever the
/// mail app answers later — or never answers — publishes and dismisses
/// nothing over the screen beneath.
@MainActor
final class ComposeHandoff: NSObject, NSSharingServiceDelegate {
    let service: NSSharingService
    var onShare: (@MainActor () -> Void)?
    var onFail: (@MainActor () -> Void)?
    /// The one-shot latch: claimed by the first callback — or by the
    /// sheet's disappearance, whichever comes first.
    private var claimed = false

    init(service: NSSharingService) {
        self.service = service
        super.init()
    }

    /// The sheet's disappearance: claim the hand-off and release both
    /// captures, so a late callback answers nothing and the draft state the
    /// closures hold can go.
    func invalidate() {
        claimed = true
        onShare = nil
        onFail = nil
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        answer(onShare)
    }

    func sharingService(
        _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error
    ) {
        answer(onFail)
    }

    private func answer(_ callback: (@MainActor () -> Void)?) {
        guard !claimed else { return }
        claimed = true
        // Release both captures before answering: the sheet keeps the
        // hand-off only for the hand-off's length, and the attempt is over
        // the moment it answers.
        onShare = nil
        onFail = nil
        callback?()
    }
}
