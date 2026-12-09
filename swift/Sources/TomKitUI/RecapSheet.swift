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
/// the sheet stays, and Copy Recap is the named way around it.
///
/// **Copy Recap** consults nothing but the pasteboard — the model and the mail
/// client are never asked, so the words on screen are exactly what gets copied.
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
    /// Read fresh on appear — the Polish button hides entirely on
    /// `.deviceNotEligible`, and every tap rechecks the rest.
    @State private var polishAvailability: NotesPolishAvailability = .available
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

    /// Said when a polish succeeded but the writer's edits are older than the
    /// request: the cleaned fields landed, the edited body did not.
    static let staleReport = "Wording cleaned — your edits were kept."
    static let emailFailedReport = "The email draft could not be opened — Copy Recap is one tap away."
    static let emailOpenedReport = "The recap draft opened in your mail app."
    static let copiedReport = "Copied"

    /// A successful polish replaces the body only when the body at request is
    /// byte-identical to the body now — the writer touched nothing since.
    static func polishReplacesBody(bodyAtRequest: String?, bodyNow: String) -> Bool {
        bodyAtRequest == Optional(bodyNow)
    }

    /// The recipient trimmed; blank is no recipient at all.
    static func emailRecipient(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        FormSheet(title: "Recap — 1:1 with \(target.personName)") {
            Section {
                TextField("Recipient", text: $recipient, selection: $recipientSelection)
                    .accessibilityIdentifier(TomIdentifiers.recapRecipient)
                    .focused($focused, equals: .recipient)
                TextField("Subject", text: $subject, selection: $subjectSelection)
                    .accessibilityIdentifier(TomIdentifiers.recapSubject)
                    .focused($focused, equals: .subject)
                TextField("", text: $bodyText, selection: $bodySelection, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(10...)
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
    private func polish() {
        guard let meeting else { return }
        let availability = model.notesPolisher.availability
        guard availability == .available else {
            if let sentence = notesPolishUnavailableSentence(availability) {
                model.publish(sentence)
            }
            return
        }
        polishing = true
        let bodyAtRequest = bodyText
        Task { @MainActor in
            do {
                let cleaned = try await model.notesPolisher.polish(RecapSections(
                    roses: meeting.rosesMd,
                    thorns: meeting.thornsMd,
                    helpNeeded: meeting.helpNeededMd
                ))
                if RecapSheet.polishReplacesBody(bodyAtRequest: bodyAtRequest, bodyNow: bodyText) {
                    bodyText = recapBody(
                        roses: cleaned.roses, thorns: cleaned.thorns, helpNeeded: cleaned.helpNeeded)
                } else {
                    model.publish(Self.staleReport)
                }
            } catch {
                let failure = (error as? NotesPolishError).map(notesPolishFailureSentence)
                    ?? notesPolishFailureSentence(.failed)
                model.publish(failure)
            }
            polishing = false
        }
    }

    /// The compose hand-off: a trimmed recipient or a missing sharing service
    /// is the same failure — the report names Copy Recap as the way around,
    /// and the sheet stays. The SDK's `perform(items:)` answers no Bool (the
    /// brief's "verify at build" landed here: `performWithItems:` is void),
    /// so a performed service *is* the opened draft — the report says so and
    /// the sheet dismisses; the send itself belongs to the mail app.
    private func openEmail() {
        guard let recipientAddress = Self.emailRecipient(recipient) else {
            model.publish(Self.emailFailedReport)
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else {
            model.publish(Self.emailFailedReport)
            return
        }
        service.subject = subject
        service.recipients = [recipientAddress]
        service.perform(withItems: [NSItemProvider(object: bodyText as NSString)])
        model.publish(Self.emailOpenedReport)
        dismiss()
    }

    /// The pasteboard and nothing else — the words on screen are exactly
    /// what gets copied, and neither the model nor the mail client is asked.
    private func copyRecap() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(bodyText, forType: .string)
        model.publish(Self.copiedReport)
    }
}
