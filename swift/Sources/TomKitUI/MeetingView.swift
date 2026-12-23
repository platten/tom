import AppKit
import SwiftUI
import TomKit
import UniformTypeIdentifiers

/// The meeting viewer, a sheet over the detail: where a past 1:1 is *read*.
/// A meeting row's body opens this; the pencil and the context menu's
/// "Edit meeting" keep opening the editor directly. Same data discipline as
/// both editors — presented with `MeetingEditTarget` (id + the name its
/// title needs + the person's email its email row prefills, never a
/// pre-fetched meeting), it re-reads the meeting on appear through
/// `getMeeting(id)`, fills typed state, and carries the same
/// publish-and-close failure line.
///
/// The body: the summary as a heading over the subtitle line
/// (`ymdHm · 30 min · channel`, the row's own wording), then the four note
/// sections in the record screen's order and titles, each rendered as
/// markdown — empty sections hide, and a meeting with no notes at all says
/// "No notes recorded." rather than drawing four empty headings.
///
/// The recap's door is the email row at the body's bottom, never the
/// toolbar: the macOS footer paints one button per slot, and the
/// two-button group that used to carry Edit + Prepare Recap dropped the
/// second (the button existed in the accessibility tree and never
/// painted). **Open Email Draft** (primary) assembles the three stored note
/// fields through `makeRecapDraft`, prefills the person's email on To and the
/// user's own address from Settings on CC — blank or missing is no recipient
/// on that line, and Mail is the editor — and hands the draft to
/// `NSSharingService.composeEmail` under the pinned subject; **Copy Recap**
/// is the pasteboard beside it. All three fields trim-blank closes the door:
/// the buttons give way to the in-body reason alone, because the recap is
/// built from these three fields and nothing else. The answers — a copy, an
/// opened draft, a failed open — render in-body near the row, not in the
/// app's report banners: the banners ride over the window beneath this
/// modal sheet. The hand-off's lifetime is the viewer's: one-shot
/// completion, invalidated and released on disappear.
///
/// Toolbar: **Edit** (primary) dismisses the viewer and then presents the
/// editor for the same meeting — one sheet at a time, the app's existing
/// feel — and **Done** cancels. No delete: deletion stays in the editor.
///
/// Debug walk: stops `[edit, email, copy, done]`, parked on Edit, same
/// claim protocol — the report names are the element identifiers.
@MainActor
struct MeetingView: View {
    private let target: MeetingEditTarget
    private let model: AppModel
    /// Fires the viewer's Edit door: dismiss here, present the editor there.
    private let onEdit: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var meeting: Meeting?
    /// The row's own feedback line: what a door answers while the viewer
    /// stays open — a copy, an opened draft, a failed open. Rendered inside
    /// the body because the app's report banners float over the window
    /// beneath the modal sheet. nil shows nothing; a success that re-renders
    /// anything clears it — the words on screen are the answer.
    @State private var rowFeedback: String?
    /// The compose hand-off's delegate, retained for the hand-off's length —
    /// and while it is non-nil an attempt is pending: the Open Email Draft
    /// button disables on it and `openEmail()` ignores a second activation,
    /// so one attempt is in flight at a time and a second tap cannot replace
    /// the retained delegate mid-flight. The service's `delegate` is weak;
    /// the hand-off retains the service so it cannot die mid-flight. The
    /// hand-off answers once — its first callback claims it and releases
    /// both captures — and the viewer's disappearance invalidates it, so a
    /// late answer publishes nothing over the screen beneath.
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

    /// The walk's stops in body order: the toolbar's Edit, then the body's
    /// email row's two doors, then Done.
    private enum Stop: Hashable {
        case edit, email, copy, done
    }

    init(
        target: MeetingEditTarget,
        model: AppModel,
        onEdit: @escaping @MainActor () -> Void
    ) {
        self.target = target
        self.model = model
        self.onEdit = onEdit
    }

    /// The door's gate: at least one of the three note fields must carry a
    /// non-blank value — a meeting whose only words are Other Notes gets no
    /// recap, because the recap is built from these three fields and nothing
    /// else. Blank means whitespace-only too.
    static func recapEnabled(roses: String, thorns: String, helpNeeded: String) -> Bool {
        ![roses, thorns, helpNeeded].allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The gate over the loaded meeting — the email row's branch and the
    /// debug walk's activation share this one predicate. The walk dispatches
    /// a stop without checking availability (`FocusWalkModifier` fires
    /// `activate` on its tick), so a closed door must be guarded there too:
    /// otherwise the walk would open the email for an Other Notes-only
    /// meeting, or one still loading.
    private var recapDoorOpen: Bool {
        Self.recapEnabled(
            roses: meeting?.fieldValue("roses") ?? "",
            thorns: meeting?.fieldValue("thorns") ?? "",
            helpNeeded: meeting?.fieldValue("help_needed") ?? ""
        )
    }

    // MARK: - The pinned statics (RecapExposureRulesTests)

    /// The failed-open report: a missing sharing service or a failed
    /// preflight answers with it, in-body near the row, with Copy Recap one
    /// tap away.
    static let emailFailedReport = "The email draft could not be opened — Copy Recap is one tap away."
    /// The success report: the one-shot completion's share branch — the
    /// draft opened in the mail app.
    static let emailOpenedReport = "The recap draft opened in your mail app."
    /// The web channel's success report: the browser took the compose URL —
    /// measured 2026-12-11, a signed-out browser lands on its start page
    /// with no draft at all, so the sentence claims the browser, not the
    /// draft, and points at where to look.
    static let webOpenedReport =
        "Your browser is opening the recap — check the draft there."
    static let copiedReport = "Copied"
    /// The closed door's in-body reason: the recap is built from the three
    /// note fields and nothing else, so a meeting whose only words are
    /// Other Notes (or none at all) gets the reason alone in place of the
    /// row's two buttons.
    static let recapClosedReason = "Nothing to recap — Roses, Thorns and Help Needed are all blank."

    /// The compose hand-off's To: and CC: — the person's email and the user's
    /// own, each trimmed. A blank or missing email is no recipient on that
    /// line — compose still opens with the empty line and Mail is the editor
    /// (the dead sheet's blocked-recipient guidance went with it; there is no
    /// recipient field to block anymore). The CC line is the recap's own
    /// address from Settings, read fresh at compose time so the screen can
    /// never hand Mail a stale one.
    static func emailRecipients(_ raw: String?) -> [String] {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return [] }
        return [trimmed]
    }

    /// The draft body's shape in Apple's Mail, measured 2026-12-09: a raw
    /// HTML-typed item arrives as plain text with its tags showing; an
    /// attributed string under `UTType.html` arrives with an empty body; an
    /// attributed string parsed from the fragment and carried under
    /// `UTType.rtf` arrives formatted. When the fragment will not parse the
    /// plain text rides instead — the markers are ugly, but the words
    /// survive.
    static func composeItems(_ body: String) -> [NSItemProvider] {
        guard let attributed = NSAttributedString(
            html: body.data(using: .utf8) ?? Data(), documentAttributes: nil)
        else {
            return [NSItemProvider(item: body as NSString, typeIdentifier: UTType.plainText.identifier)]
        }
        return [NSItemProvider(item: attributed, typeIdentifier: UTType.rtf.identifier)]
    }

    var body: some View {
        FormSheet(title: "1:1 with \(target.personName)") {
            if let meeting {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meeting.summary)
                            .font(.title2.weight(.semibold))
                        Text(meetingSubtitle(meeting))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The section titles are `SectionHeader` text rather than
                // `Section(…)` form headers: a heading-traited form header
                // vends no accessibility value on macOS (TomStyle's recorded
                // finding), and the flow test reads these titles by value.
                if !meeting.fieldValue("roses").isEmpty {
                    Section {
                        SectionHeader("Roses (wins, things going well)")
                        MarkdownText(meeting.fieldValue("roses"))
                    }
                }
                if !meeting.fieldValue("thorns").isEmpty {
                    Section {
                        SectionHeader("Thorns (challenges, frustrations, blockers)")
                        MarkdownText(meeting.fieldValue("thorns"))
                    }
                }
                if !meeting.fieldValue("help_needed").isEmpty {
                    Section {
                        SectionHeader("Help Needed (support requested)")
                        MarkdownText(meeting.fieldValue("help_needed"))
                    }
                }
                if !meeting.fieldValue("other_notes").isEmpty {
                    Section {
                        SectionHeader("Other Notes")
                        MarkdownText(meeting.fieldValue("other_notes"))
                    }
                }
                if meeting.fieldValue("roses").isEmpty && meeting.fieldValue("thorns").isEmpty
                    && meeting.fieldValue("help_needed").isEmpty && meeting.fieldValue("other_notes").isEmpty {
                    Section {
                        Text("No notes recorded.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                // The recap's door, in the body where it paints — the
                // FeedsView in-body action row pattern, never a toolbar
                // group. Open Email Draft is the row's primary (bordered,
                // like the person card's Complete); Copy Recap is flat. The
                // gate and the answers render here, in-body: the app's
                // report banners ride over the window beneath this modal
                // sheet, and the very sentence that tells the reader what to
                // do next would be hidden by the sheet it belongs to.
                Section {
                    if recapDoorOpen {
                        HStack(spacing: 12) {
                            Button("Open Email Draft") { openEmail() }
                                .buttonStyle(.bordered)
                                .disabled(composeHandoff != nil)
                                .accessibilityIdentifier(TomIdentifiers.meetingViewEmail)
                                .focused($focused, equals: .email)
                            Button("Copy Recap") { copyRecap() }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier(TomIdentifiers.meetingViewCopy)
                                .focused($focused, equals: .copy)
                            Spacer()
                        }
                        if let rowFeedback {
                            Text(rowFeedback)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(Self.recapClosedReason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } hidden: {
            #if DEBUG
            // Nothing stacks above this sheet — the editor is presented only
            // after the viewer has gone — so its report is simply on while it
            // is open, and the detail's gate gained `meetingViewTarget == nil`
            // for exactly that.
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                Button("Edit") {
                    edit()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.meetingViewEdit)
                .focused($focused, equals: .edit)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(TomIdentifiers.meetingViewDone)
                .focused($focused, equals: .done)
            }
        }
        .onAppear {
            // Real focus for the typing channels parks on the primary door;
            // the walk's park on its first declared stop and its claim follow
            // beside them, through `FocusWalkModifier` on this chain, like
            // every sheet here.
            focused = .edit
            load()
        }
        .onDisappear {
            // The viewer's lifetime owns the hand-off: leaving invalidates
            // it and releases its captures, so a late answer — or a missing
            // one — publishes nothing over the screen beneath.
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
    /// The four stops, static and never empty — parked on Edit, the sheet's
    /// primary.
    private static let walkStops: [Stop] = [.edit, .email, .copy, .done]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .edit: TomIdentifiers.meetingViewEdit
        case .email: TomIdentifiers.meetingViewEmail
        case .copy: TomIdentifiers.meetingViewCopy
        case .done: TomIdentifiers.meetingViewDone
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .edit: edit()
        case .email:
            // The walk dispatches without checking the gate, so a closed
            // door stays closed here: the viewer stays open.
            guard recapDoorOpen else { return }
            openEmail()
        case .copy:
            guard recapDoorOpen else { return }
            copyRecap()
        case .done: dismiss()
        }
    }
    #endif

    /// The sheet reads the meeting's fields on appear rather than being
    /// handed them; a meeting that cannot be read closes the sheet under one
    /// published sentence — the editors' precedent for a failed load.
    private func load() {
        do {
            meeting = try model.service.getMeeting(id: target.id)
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    /// Edit from the viewer: the viewer goes first, the editor is presented
    /// after — one sheet at a time. The target is remembered *before* the
    /// dismissal starts, so the viewer's `onDismiss` always finds it.
    private func edit() {
        onEdit()
        dismiss()
    }

    /// The compose hand-off: `makeRecapDraft` over the three stored fields,
    /// the person's email prefilled (blank or missing is no recipient —
    /// compose still opens and Mail is the editor), the user's own address
    /// from Settings on the CC line (read fresh here, and blank or unreadable
    /// is no CC), and the pinned subject. A
    /// missing sharing service takes the failed-open report, and the viewer
    /// stays. `canPerform` is deliberately not consulted: it answers false
    /// for the HTML item even when the hand-off completes (measured
    /// 2026-12-09), so the delegate stays the only signal.
    ///
    /// The draft's body rides as an attributed string parsed from the HTML
    /// fragment (`composeItems`), so the mail client renders the writer's
    /// formatting — headings, lists, quotes, rules, emphasis, code, links —
    /// instead of receiving its markers as text. Copy Recap stays plain: the
    /// pasteboard keeps `recapBody`.
    ///
    /// `perform(withItems:)` answers no Bool, so the delegate is the
    /// service's only signal: `didShareItems` is the hand-off completing —
    /// for composeEmail, the draft opened in the mail app, which is also the
    /// moment the hand-off fills the Cc field with the user's address — and
    /// `didFailToShareItems` the hand-off failing. One attempt at a time:
    /// while a hand-off is out the button is disabled and this guard answers
    /// the walk's direct activation. The viewer is read-only, so there is no
    /// draft that can go stale mid-flight — the dead sheet's snapshot rule
    /// died with it.
    private func openEmail() {
        guard composeHandoff == nil else { return }
        guard recapDoorOpen, let meeting else { return }
        guard let draft = makeRecapDraft(
            roses: meeting.fieldValue("roses"),
            thorns: meeting.fieldValue("thorns"),
            helpNeeded: meeting.fieldValue("help_needed"),
            personName: target.personName,
            occurredAt: meeting.occurredAt
        ) else { return }
        // The user's own address on the CC line, read fresh at compose time —
        // an unreadable store answers no CC rather than taking the hand-off
        // down, the same flattening the settings screen keeps.
        // `NSSharingService` has no CC of its own (measured 2026-12-11: the
        // public surface exposes only `recipients`), so the address rides the
        // hand-off and `didShareItems` fills Mail's Cc field once the draft
        // is open.
        let cc = Self.emailRecipients((try? model.service.userEmail()) ?? nil).first
        // Web mail: with a browser as the mailto default the sharing
        // service's item is dropped (measured 2026-12-11: Chrome claims the
        // hand-off and opens a new tab), so the draft opens through Gmail's
        // web compose URL instead — To, Cc, Subject and the body as plain
        // text, the same trade Copy Recap makes.
        if ComposeHandoff.isWebMailClient(ComposeHandoff.mailClientBundleID()) {
            let body = recapBody(
                roses: meeting.fieldValue("roses"),
                thorns: meeting.fieldValue("thorns"),
                helpNeeded: meeting.fieldValue("help_needed")
            )
            if let url = ComposeHandoff.webComposeURL(
                to: Self.emailRecipients(target.personEmail).first,
                cc: cc,
                subject: draft.subject,
                body: body
            ), NSWorkspace.shared.open(url) {
                rowFeedback = Self.webOpenedReport
            } else {
                rowFeedback = Self.emailFailedReport
            }
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else {
            rowFeedback = Self.emailFailedReport
            return
        }
        service.subject = draft.subject
        service.recipients = Self.emailRecipients(target.personEmail)
        let items = Self.composeItems(draft.body)
        let handoff = ComposeHandoff(service: service, ccAddress: cc)
        handoff.onShare = {
            composeHandoff = nil
            rowFeedback = Self.emailOpenedReport
        }
        handoff.onFail = {
            composeHandoff = nil
            rowFeedback = Self.emailFailedReport
        }
        composeHandoff = handoff
        service.delegate = handoff
        service.perform(withItems: items)
    }

    /// The pasteboard and nothing else — the model and the mail client are
    /// never consulted, so the stored fields are exactly what gets copied.
    /// The confirmation renders in-body near the row: the viewer stays open,
    /// and the app's report banners ride beneath it.
    private func copyRecap() {
        guard recapDoorOpen, let meeting else { return }
        let body = recapBody(
            roses: meeting.fieldValue("roses"),
            thorns: meeting.fieldValue("thorns"),
            helpNeeded: meeting.fieldValue("help_needed")
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(body, forType: .string)
        rowFeedback = Self.copiedReport
    }

    /// The row's subtitle wording, verbatim: `ymdHm · 30 min · channel`,
    /// each part only when the meeting carries it — the file-scope line in
    /// `PersonDetailView.swift`, so the viewer's header renders the very
    /// same sentence.
    private func meetingSubtitle(_ meeting: Meeting) -> String {
        meetingSubtitleLine(meeting)
    }
}

/// The compose hand-off's delegate: `perform(withItems:)` answers no Bool,
/// so these two callbacks are the service's only signal about the hand-off —
/// `didShareItems` the draft opened in the mail app, `didFailToShareItems`
/// it could not, and the viewer keeps its screen either way until told
/// otherwise. It retains the service (the service's `delegate` is weak), so
/// the hand-off cannot die mid-flight; the viewer retains it for the
/// hand-off's length.
///
/// One-shot: the first callback to arrive claims the hand-off, releases both
/// captures, and answers — the second signal on the same attempt is silence.
/// And the viewer's disappearance calls `invalidate()`: the attempt is over,
/// the captures (which hold the viewer's state) go, and whatever the mail
/// app answers later — or never answers — publishes nothing over the screen
/// beneath.
///
/// The share callback also fills the Cc line: the platform's sharing service
/// carries no CC of its own, so the user's address rides the hand-off and
/// lands in Mail's Cc field through System Events once the draft is open.
/// No address, or an invalidated attempt, fills nothing.
@MainActor
final class ComposeHandoff: NSObject, NSSharingServiceDelegate {
    let service: NSSharingService
    var onShare: (@MainActor () -> Void)?
    var onFail: (@MainActor () -> Void)?
    /// The user's own address for the Cc line, or nil for no CC. The
    /// platform's sharing service carries no CC of its own, so the address
    /// rides here and the hand-off fills Mail's Cc field once the draft is
    /// open — the compose window is in the accessibility tree by the time
    /// the delegate fires, and the field takes the address as a real
    /// recipient (measured 2026-12-11).
    let ccAddress: String?
    /// The fill's runner — (draft subject, address) — injectable so the suite
    /// pins the contract without Apple. Nil is the System Events fill.
    let ccFiller: (@MainActor (String, String) -> Void)?
    /// The one-shot latch: claimed by the first callback — or by the
    /// viewer's disappearance, whichever comes first.
    private var claimed = false

    init(
        service: NSSharingService,
        ccAddress: String? = nil,
        ccFiller: (@MainActor (String, String) -> Void)? = nil
    ) {
        self.service = service
        self.ccAddress = ccAddress
        self.ccFiller = ccFiller
        super.init()
    }

    /// The viewer's disappearance: claim the hand-off and release both
    /// captures, so a late callback answers nothing and the state the
    /// closures hold can go.
    func invalidate() {
        claimed = true
        onShare = nil
        onFail = nil
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        guard !claimed else { return }
        fillCc()
        answer(onShare)
    }

    func sharingService(
        _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error
    ) {
        answer(onFail)
    }

    /// The CC fill: System Events sets the Cc field of Mail's frontmost
    /// window — the draft this hand-off just opened — but only while that
    /// window's own Subject field still reads the draft's subject: the
    /// frontmost window is the platform's only identity signal, and the
    /// subject guard refuses the fill when something else (the Inbox, a
    /// different meeting's draft) holds it. A missing window or a refused
    /// automation answers nothing — the draft is open either way, and a
    /// missing CC is not a failure the viewer reports.
    private func fillCc() {
        guard let ccAddress, let subject = service.subject, !subject.isEmpty else { return }
        if let ccFiller {
            ccFiller(subject, ccAddress)
            return
        }
        // The client is the mailto default — the same door the sharing
        // service walks — and only the two clients with a measured channel
        // get one: an unknown or unresolved client leaves the draft open and
        // un-CC'd rather than letting one client's channel touch another's
        // windows.
        switch Self.ccChannel(for: Self.mailClientBundleID()) {
        case .outlook:
            Self.outlookCcFill(subject: subject, address: ccAddress)
        case .appleMail:
            Self.systemCcFill(subject, ccAddress)
        case .none:
            break
        }
    }

    /// Which client's Cc channel runs for a mailto default: the two clients
    /// with a measured channel, or none. Pure, because the branch is the
    /// routing contract — an unresolved default is no channel, never a guess
    /// at one.
    enum CcChannel: Equatable {
        case outlook
        case appleMail
        case none
    }

    static func ccChannel(for bundleID: String?) -> CcChannel {
        if bundleID == "com.microsoft.Outlook" { return .outlook }
        if bundleID == "com.apple.mail" { return .appleMail }
        return .none
    }

    /// The browser mail clients: with a browser as the mailto default the
    /// sharing service's item is dropped (measured 2026-12-11: Chrome claims
    /// the hand-off and opens a new tab), so the draft opens through Gmail's
    /// web compose URL instead. The URL is the Gmail web app, browser-
    /// agnostic; measured with Chrome (the mailto default) and Brave (the
    /// https default, where the compose opened in a new tab beside the
    /// signed-in Gmail tab). The address rides the `cc` parameter — no Cc
    /// channel fills anything on this path.
    static func isWebMailClient(_ bundleID: String?) -> Bool {
        switch bundleID {
        case "com.google.Chrome", "com.brave.Browser", "com.apple.Safari",
             "org.mozilla.firefox", "com.microsoft.edgemac":
            true
        default:
            false
        }
    }

    /// Gmail's web compose URL: `view=cm&fs=1` with To, Cc, Subject and the
    /// body. The body rides as a plain-text parameter — a URL carries no
    /// formatting, the same trade Copy Recap makes — and a missing address
    /// rides no parameter at all, so the Cc line stays empty rather than
    /// taking an empty `cc`. The browser opens it in a new tab (a new window
    /// when it has none): measured 2026-12-11 both beside a signed-in Gmail
    /// tab and in a browser with no Gmail tab at all.
    static func webComposeURL(
        to: String?, cc: String?, subject: String, body: String
    ) -> URL? {
        guard let su = webParam(subject), let bodyEnc = webParam(body) else { return nil }
        var query = "view=cm&fs=1"
        if let to, !to.isEmpty {
            guard let toEnc = webParam(to) else { return nil }
            query += "&to=\(toEnc)"
        }
        if let cc, !cc.isEmpty {
            guard let ccEnc = webParam(cc) else { return nil }
            query += "&cc=\(ccEnc)"
        }
        query += "&su=\(su)&body=\(bodyEnc)"
        return URL(string: "https://mail.google.com/mail/?\(query)")
    }

    /// A URL parameter's value: everything but the unreserved characters and
    /// the at-sign percent-encoded, so an ampersand or an equals inside the
    /// body stays inside the parameter while an address reads as an address
    /// (`@` is legal unencoded in a query). Fails closed: an encoding that
    /// will not land answers no URL rather than a raw one.
    static func webParam(_ raw: String) -> String? {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~@")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    /// The mail client the hand-off opens: the system's mailto default —
    /// the same door the sharing service walks through, so the channel and
    /// the client can never disagree.
    static func mailClientBundleID() -> String? {
        guard let url = URL(string: "mailto:") else { return nil }
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            return nil
        }
        return Bundle(url: appURL)?.bundleIdentifier
    }

    static func systemCcFill(_ subject: String, _ address: String) {
        var err: NSDictionary?
        let script = NSAppleScript(source: ccFillScript(subject: subject, address: address))
        _ = script?.executeAndReturnError(&err)
    }

    /// The fill's script, pinned by the suite: Mail's frontmost window
    /// (`window 1`) is the draft the hand-off just opened, and its Subject
    /// field — plain readable text on compose windows, an error on the Inbox
    /// — confirms it before the Cc field takes the address. Both strings are
    /// AppleScript-escaped; the subject carries the person's name, which is
    /// free text.
    static func ccFillScript(subject: String, address: String) -> String {
        return """
        tell application "System Events"
          tell process "Mail"
            if (count of windows) > 0 then
              set w to window 1
              try
                if (value of text field "Subject:" of w) is \(appleScriptLiteral(subject)) then
                  set value of text field "Cc:" of w to \(appleScriptLiteral(address))
                end if
              end try
            end if
          end tell
        end tell
        """
    }

    /// Outlook's channel, measured 2026-12-11: its compose window exposes no
    /// accessibility children at all — the header fields Mail answers for do
    /// not exist there — and its scripting dictionary cannot see an open
    /// compose, so the Cc line is typed, not scripted: a synthesized click on
    /// the window's Cc button (the field appears and takes the caret), the
    /// address, then Return to commit it into a chip. The stages are
    /// scheduled, not slept — the viewer must not freeze for the chain — and
    /// a client that is not there, or a window that never opened, answers
    /// nothing, the same floor as the scripted channel.
    static func outlookCcFill(subject: String, address: String) {
        // The lookups run off the main actor: System Events is another
        // process, and a slow answer must not freeze the viewer for the
        // chain — measured 2026-12-11: an off-main execute answers fine
        // while the main runloop pumps (a blocked main deadlocks the wait,
        // which is why the probe scripts that blocked main saw nothing).
        // Only the synthesized events post on main.
        DispatchQueue.global(qos: .userInitiated).async {
            guard let outlook = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.microsoft.Outlook"
            ).first,
                outlookComposeFrame(subject: subject) != nil
            else { return }
            DispatchQueue.main.async {
                outlook.activate()
                // Every stage re-checks the target — off main for the same
                // reason — before posting: a window that closed, or an app
                // that quit mid-chain, must not hand the next synthesized
                // event to whoever took the focus. The click stage takes
                // its point from the FRESH frame, not the one the chain
                // started on: the window may have moved in between. An
                // uncancellable queue typing into the wrong window is worse
                // than no CC at all.
                //
                // Each stage schedules the next only after passing its own
                // check, so the chain is ordered by its own success, not by
                // the clock: a typing that failed its gate skips the Return
                // behind it, and a Return never posts for an address that
                // was never typed.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    recheck(subject) { frame in
                        postClick(at: outlookCcButtonPoint(
                            origin: frame.origin, size: frame.size))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            recheck(subject, focus: true) { _ in
                                postText(address)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    recheck(subject, focus: true) { _ in
                                        postReturn()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// A stage's re-check: the lookup off main, the stage's events back on
    /// it — and a target that has gone stops the stage. `focus` adds the
    /// Cc field's caret to the check: Outlook's compose exposes no
    /// accessibility children of its own, but the process's focused element
    /// is readable (measured 2026-12-11: AXTextArea on the body, AXTextField
    /// once the Cc field has taken the caret), which is the focus check the
    /// window itself denies. A focus that has moved off the Cc field stops
    /// the stage rather than typing the address into whatever took it.
    private static func recheck(
        _ subject: String,
        focus: Bool = false,
        _ stage: @MainActor @escaping (CGRect) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let frame = outlookComposeFrame(subject: subject) else { return }
            let focused = !focus || ccFieldHoldsFocus(windowY: frame.origin.y)
            DispatchQueue.main.async {
                if focused { stage(frame) }
            }
        }
    }

    /// Whether Outlook's focused element is the Cc field — a text field on
    /// the Cc row, which is the only row a caret lands there. Pinned by the
    /// suite. The role alone proves neither identity nor placement, and the
    /// measurement gives both: the Cc caret sits 211pt below the window's
    /// top (the To row is ~175, the Subject row ~265), so the row band is
    /// the identity check.
    static func ccFieldHoldsFocus(windowY: Double) -> Bool {
        var err: NSDictionary?
        let script = NSAppleScript(source: ccFieldFocusScript(windowY: windowY))
        return script?.executeAndReturnError(&err).stringValue == "1"
    }

    static func ccFieldFocusScript(windowY: Double) -> String {
        """
        tell application "System Events"
          tell process "Microsoft Outlook"
            try
              set f to value of attribute "AXFocusedUIElement"
              if (role of f) is not "AXTextField" then return false
              set pos to position of f
              set dy to (item 2 of pos) - \(windowY)
              if dy < 195 or dy > 235 then return false
              return true
            on error
              return false
            end try
          end tell
        end tell
        """
    }

    /// The compose window's frame, by the only handle its title gives:
    /// Outlook titles the compose "<subject> • <account>", and the titles
    /// are read through System Events — the same channel the Mail fill
    /// already runs on, and the only one whose permission the release
    /// sandbox carries. CGWindowList's names are screen-recording-gated
    /// (measured 2026-12-11: an ungranted bundle sees nil names on windows
    /// a granted process names), and TOM has never asked. Exactly one
    /// window may carry the subject; two same-subject drafts are ambiguous
    /// and the fill skips them — the same floor the Mail channel keeps.
    static func outlookComposeFrame(subject: String) -> CGRect? {
        var err: NSDictionary?
        let script = NSAppleScript(source: """
        tell application "System Events"
          tell process "Microsoft Outlook"
            set titleHits to 0
            set geomLanded to false
            set px to 0
            set py to 0
            set sw to 0
            set sh to 0
            repeat with w in windows
              try
                if (name of w) contains \(appleScriptLiteral(subject)) then
                  set titleHits to titleHits + 1
                  set p to position of w
                  set sz to size of w
                  set px to item 1 of p
                  set py to item 2 of p
                  set sw to item 1 of sz
                  set sh to item 2 of sz
                  set geomLanded to true
                end if
              end try
            end repeat
            if titleHits is 1 and geomLanded then
              return (px as text) & "," & (py as text) & "," & (sw as text) & "," & (sh as text)
            end if
            return ""
          end tell
        end tell
        """)
        guard let answer = script?.executeAndReturnError(&err).stringValue,
              !answer.isEmpty
        else { return nil }
        return outlookFrameParsing(answer)
    }

    /// The frame script's one-line answer — "x,y,width,height" — or nil
    /// when the compose never opened, the match was ambiguous, the geometry
    /// never landed, or the process was not there. A zero or negative span
    /// is a geometry that never landed: the Cc button's place is measured
    /// off the width, so a zero-width frame would aim the click off the
    /// window.
    static func outlookFrameParsing(_ answer: String) -> CGRect? {
        let parts = answer.split(separator: ",")
        guard parts.count == 4,
              let x = Double(parts[0]), let y = Double(parts[1]),
              let width = Double(parts[2]), let height = Double(parts[3]),
              width > 0, height > 0
        else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// AppleScript's string grammar: backslashes, quotes and newlines
    /// survive as themselves inside the literal.
    static func appleScriptLiteral(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// The Cc button's place, measured from the probe's capture: the header
    /// cluster is right-anchored — 108pt in from the right edge at any
    /// width — and the To row sits 173pt below the window's top.
    static func outlookCcButtonPoint(origin: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: origin.x + size.width - 108, y: origin.y + 173)
    }

    private static func postClick(at point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(
            mouseEventSource: source, mouseType: .leftMouseDown,
            mouseCursorPosition: point, mouseButton: .left)
        let up = CGEvent(
            mouseEventSource: source, mouseType: .leftMouseUp,
            mouseCursorPosition: point, mouseButton: .left)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func postText(_ string: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        let units = Array(string.utf16)
        guard !units.isEmpty else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        down?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        up?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func postReturn() {
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true)?
            .post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false)?
            .post(tap: .cghidEventTap)
    }

    private func answer(_ callback: (@MainActor () -> Void)?) {
        guard !claimed else { return }
        claimed = true
        // Release both captures before answering: the viewer keeps the
        // hand-off only for the hand-off's length, and the attempt is over
        // the moment it answers.
        onShare = nil
        onFail = nil
        callback?()
    }
}
