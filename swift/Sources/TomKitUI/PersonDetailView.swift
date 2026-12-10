import SwiftUI
import TomKit

/// The person detail: the window toolbar's three actions (record, edit,
/// archive), the archived card with its Restore, the info card (cadence line, email, next booking,
/// notes), then three sections — open items with their four buttons each,
/// recent meetings whose rows open the viewer (the pencil opens the editor),
/// and the done list's last
/// twenty with a reopen each. Every sentence is verbatim tested prose,
/// including the emoji and the × in `carried ×n`.
///
/// Firing a due row, a people row or a search hit lands *here*, beside the
/// people list (`PeopleView`'s two panes), keyed by
/// `model.selectedPersonId`. There is no back arrow any more: the list stays
/// on screen, and choosing someone else is the way out. The actions sit in
/// the window toolbar, where a macOS window keeps the commands for what its
/// content shows, and the person's name is the navigation title as well as
/// the page heading.
///
/// Record-meeting opens the record sheet through this screen's own
/// hosting — the editor's `sheet(item:)` grammar — which is where Ruling M
/// always meant it to live; the placeholder that stood in for it is gone.
/// The detail's archive asks through the list's shared confirm sheet, and
/// confirming clears the selection afterwards, because archiving has always
/// backed out rather than staying to show the archived card.
///
/// The debug walk follows PeopleView's protocol exactly: a logical `@State`
/// pointer (no focus write from a detail after programmatic navigation lands
/// on this SDK), parked on the first stop, reported through the invisible
/// `focus-report` text, hidden while any sheet this view presented is open
/// (one report at a time), and firing a walked stop runs the very action its
/// button and Return handler run.
@MainActor
public struct PersonDetailView: View {
    private let model: AppModel
    private let personId: Int64

    @State private var person: Person?
    @State private var openItems: [ActionItem] = []
    @State private var doneItems: [ActionItem] = []
    @State private var meetings: [Meeting] = []
    @State private var nextEvent: CalendarEvent?
    /// The five sheets this screen can present; setting one presents it.
    @State private var archiveTarget: ArchiveTarget?
    @State private var itemEditTarget: ItemEditTarget?
    @State private var meetingEditTarget: MeetingEditTarget?
    @State private var meetingViewTarget: MeetingEditTarget?
    /// The editor the viewer's Edit door asked for, held until the viewer is
    /// gone — the handoff is dismiss-then-present, never present-over.
    @State private var pendingMeetingEdit: MeetingEditTarget?
    @State private var recordTarget: RecordTarget?
    @FocusState private var focused: FocusStop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: FocusStop?
    /// The walk claim this screen took — the report line gates on being the
    /// topmost claimer.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this screen owns the walk — its claim is the topmost on the
    /// model's stack.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops, in the order the body declares them: toolbar left to
    /// right (record, edit, then archive *or* the card's Restore), then each
    /// open item's four buttons, each meeting row, each done row's reopen.
    /// A toolbar button holds no keyboard focus the walk could write, and
    /// needs none: activation calls the stop's action directly.
    private enum FocusStop: Hashable {
        case record, edit, archive, unarchive
        case complete(Int64), carry(Int64), pin(Int64), itemEdit(Int64)
        case meeting(Int64), reopen(Int64)
    }

    public init(model: AppModel, personId: Int64) {
        self.model = model
        self.personId = personId
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let person {
                    Text(person.name)
                        .pageTitle()
                    if person.isArchived {
                        archivedCard
                    }
                    infoCard
                    section("Open items")
                    if openItems.isEmpty {
                        EmptyState(systemImage: "checkmark.seal", words: "Nothing open. 🎉")
                    }
                    ForEach(openItems, id: \.id) { openItemRow($0) }
                    section("Recent meetings")
                    if meetings.isEmpty {
                        EmptyState(
                            systemImage: "calendar",
                            words: "No meetings yet — log the first 1:1 with the button above."
                        )
                    }
                    ForEach(meetings, id: \.id) { meetingRow($0) }
                    section("Recently done")
                    if doneItems.isEmpty {
                        EmptyState(systemImage: "checkmark.seal", words: "Nothing completed yet.")
                    }
                    ForEach(doneItems, id: \.id) { doneItemRow($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        #if DEBUG
        // The walk's report, over the page rather than in it so it takes no
        // line of its own; hidden while any sheet this screen presented is
        // open — the sheet owns the walk meanwhile and carries its own
        // report (one visible report only), including the person form,
        // which the shell hosts above this view rather than here.
        .overlay(alignment: .topLeading) {
            if person != nil && archiveTarget == nil && itemEditTarget == nil
                && meetingEditTarget == nil && meetingViewTarget == nil
                && recordTarget == nil && !model.personFormPresented, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .navigationTitle(person?.name ?? "People")
        .toolbar {
            if let person {
                toolbarActions(person)
            }
        }
        .onAppear {
            reload()
        }
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        .onChange(of: personId) { _, _ in
            // The container hands a new id without rebuilding the view when
            // it can; reload and re-park like a fresh appear — the re-park
            // stays the view's own write because the modifier's claim rides
            // the view's lifetime, not this parameter.
            reload()
            #if DEBUG
            walkedStop = focusStops.first
            #endif
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { focusStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
        // A successful archive pops back to the list — the hook fires on
        // that success only, so a cancelled ask leaves the detail exactly
        // as it was.
        .sheet(item: $archiveTarget) { target in
            ArchiveConfirmView(target: target, model: model) {
                model.showPersonList()
            }
        }
        .sheet(item: $itemEditTarget) { target in
            ItemEditView(target: target, model: model)
        }
        .sheet(item: $meetingEditTarget) { target in
            MeetingEditView(target: target, model: model)
        }
        .sheet(item: $meetingViewTarget, onDismiss: {
            presentPendingMeetingEdit()
        }) { target in
            MeetingView(target: target, model: model) {
                // Edit from the viewer: one sheet at a time — the viewer is
                // remembered here, and presented only once it is gone.
                pendingMeetingEdit = target
            }
        }
        .sheet(item: $recordTarget) { target in
            RecordView(target: target, model: model)
        }
        // A sheet of this view's own carries a draft; report it so "Schedule
        // new 1:1" defers its navigation instead of unmounting the sheet away
        // mid-keystroke (see `AppModel.setDetailSheetPresented`).
        .onChange(of: anyDetailSheetUp) { _, up in
            model.setDetailSheetPresented(up)
        }
        .onAppear { model.setDetailSheetPresented(anyDetailSheetUp) }
        // The owner disappearing — an archive popping the detail, a section
        // change removing it — tears the sheets down without the change
        // observer ever running, so release the wait here: a Schedule deferred
        // by one of these sheets must not strand behind a sheet that is
        // already gone (see `AppModel.setDetailSheetPresented`).
        .onDisappear { model.setDetailSheetPresented(false) }
    }

    /// Whether any of this view's own sheets is up — the drafts "Schedule new
    /// 1:1" must not discard by navigating away. The viewer's queued editor
    /// counts too: the viewer-to-editor handoff is one sheet at a time, and
    /// counting the pending editor keeps Schedule from preempting it mid-flight.
    private var anyDetailSheetUp: Bool {
        archiveTarget != nil || itemEditTarget != nil || meetingEditTarget != nil
            || meetingViewTarget != nil || recordTarget != nil
            || pendingMeetingEdit != nil
    }

    #if DEBUG
    /// The stops the walk visits, each only while the body drew it: archive
    /// while unarchived, Restore while archived, per-item and per-row stops
    /// while those rows exist. Record and edit always lead the list,
    /// so it is never empty and the walk always has somewhere to stand.
    private var focusStops: [FocusStop] {
        var stops: [FocusStop] = [.record, .edit]
        if person?.isArchived == false {
            stops.append(.archive)
        }
        if person?.isArchived == true {
            stops.append(.unarchive)
        }
        for item in openItems {
            stops.append(.complete(item.id))
            stops.append(.carry(item.id))
            stops.append(.pin(item.id))
            stops.append(.itemEdit(item.id))
        }
        for meeting in meetings {
            stops.append(.meeting(meeting.id))
        }
        for item in doneItems {
            stops.append(.reopen(item.id))
        }
        return stops
    }

    /// Each stop's report name — the very identifier its element carries,
    /// which is the string `TomAppSession.focus` walks toward.
    private func stopIdentifier(_ stop: FocusStop) -> String {
        switch stop {
        case .record: TomIdentifiers.recordMeeting
        case .edit: TomIdentifiers.editPerson
        case .archive: TomIdentifiers.archivePerson
        case .unarchive: TomIdentifiers.unarchivePerson
        case .complete(let id): TomIdentifiers.completeItem(itemId: id)
        case .carry(let id): TomIdentifiers.carryItem(itemId: id)
        case .pin(let id): TomIdentifiers.pinItem(itemId: id)
        case .itemEdit(let id): TomIdentifiers.editItem(itemId: id)
        case .meeting(let id): TomIdentifiers.meeting(meetingId: id)
        case .reopen(let id): TomIdentifiers.reopen(itemId: id)
        }
    }

    /// Fires a stop through the same private methods the buttons and
    /// Return handlers call — the walk replaces how a stop gets focus, never
    /// what it does.
    private func activate(_ stop: FocusStop) {
        switch stop {
        case .record: presentRecord()
        case .edit: editPerson()
        case .archive: askArchive()
        case .unarchive: restore()
        case .complete(let id): complete(id)
        case .carry(let id): carry(id)
        case .pin(let id): togglePin(id)
        case .itemEdit(let id): editItem(id)
        case .meeting(let id): openMeeting(id)
        case .reopen(let id): reopen(id)
        }
    }
    #endif

    /// The window toolbar's actions for this person: record, edit, and
    /// archive only while the person is active (an archived person's way
    /// back is the card's Restore).
    @ToolbarContentBuilder
    private func toolbarActions(_ person: Person) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                presentRecord()
            } label: {
                Label("Record meeting", systemImage: "calendar.badge.plus")
            }
            .help("Record meeting")
            .accessibilityIdentifier(TomIdentifiers.recordMeeting)
            Button {
                editPerson()
            } label: {
                Label("Edit person", systemImage: "square.and.pencil")
            }
            .help("Edit person")
            .accessibilityIdentifier(TomIdentifiers.editPerson)
            if !person.isArchived {
                Button {
                    askArchive()
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .help("Archive")
                .accessibilityIdentifier(TomIdentifiers.archivePerson)
            }
        }
    }

    /// The grey box that sits above everything else once archived: what it
    /// means, what it keeps, and the Restore that undoes it.
    @ViewBuilder
    private var archivedCard: some View {
        NoticeCard(
            systemImage: "archivebox.fill",
            title: "Archived — out of the queue",
            detail: "History stays intact. Restore to put them back in the list."
        ) {
            Button {
                restore()
            } label: {
                Text("Restore")
            }
            .accessibilityIdentifier(TomIdentifiers.unarchivePerson)
            .focused($focused, equals: .unarchive)
            .onKeyPress(.return) {
                restore()
                return .handled
            }
        }
    }

    /// The info card: the cadence line (`weekly · starts 2026-… · 09:00`
    /// with the team segment when there is one — a `CalendarDay`'s
    /// description is already the `YYYY-MM-DD` display form, and the hour
    /// reads the stored "HH:MM" or the core's 09:00 default), the email
    /// line, the next booking when a feed has one, and the notes when there
    /// are any.
    @ViewBuilder
    private var infoCard: some View {
        if let person {
            VStack(alignment: .leading, spacing: 4) {
                Text(cadenceLine(person))
                if let email = person.email {
                    Text(email)
                        .foregroundStyle(.secondary)
                }
                if let nextEvent {
                    Text("Next up: \(nextEvent.summary) · \(ymdHm(nextEvent.startAt))")
                        .foregroundStyle(.secondary)
                }
                if !person.notes.isEmpty {
                    Text(person.notes)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.background.secondary, in: tomCardShape)
            .overlay(tomCardShape.strokeBorder(.separator.opacity(0.5)))
        }
    }

    private func cadenceLine(_ person: Person) -> String {
        var line = cadenceLabel(person.cadence)
        if person.cadence != .none {
            // The effective start, read the way the form prefills it: the
            // stored day, else the local day of the creation instant.
            let start = person.cadenceAnchor ?? CalendarDay(localDate: person.createdAt)
            line += " · starts \(start) · \(person.seriesTime ?? "09:00")"
        }
        if let team = person.team {
            line += " · \(team)"
        }
        return line
    }

    /// The section headings, one voice for all three — the app-wide one.
    private func section(_ title: String) -> some View {
        SectionHeader(title)
    }

    /// One open item: title and the state line (`new`, `carried ×n`,
    /// `pinned`, joined by " · "), then the four buttons the card has always
    /// had. No identifier on the body — the open card never carried a key and
    /// nothing waits on it; the buttons keep their own ids because no ancestor
    /// overrides them.
    @ViewBuilder
    private func openItemRow(_ item: ActionItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text)
                    .fontWeight(.medium)
                Text(itemSubtitle(item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            // The row's one primary: labeled and bordered, so the action a
            // row most often needs is the one that reads as a button — the
            // other three stay icons.
            Button {
                complete(item.id)
            } label: {
                Label("Complete", systemImage: "checkmark")
            }
            .buttonStyle(.bordered)
            .help("Complete")
            .accessibilityIdentifier(TomIdentifiers.completeItem(itemId: item.id))
            .focused($focused, equals: .complete(item.id))
            .onKeyPress(.return) {
                complete(item.id)
                return .handled
            }
            Button {
                carry(item.id)
            } label: {
                Image(systemName: "arrow.right")
            }
            .buttonStyle(.borderless)
            .help("Carry over")
            .accessibilityIdentifier(TomIdentifiers.carryItem(itemId: item.id))
            .focused($focused, equals: .carry(item.id))
            .onKeyPress(.return) {
                carry(item.id)
                return .handled
            }
            Button {
                togglePin(item.id)
            } label: {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help("Pin/unpin")
            .accessibilityIdentifier(TomIdentifiers.pinItem(itemId: item.id))
            .focused($focused, equals: .pin(item.id))
            .onKeyPress(.return) {
                togglePin(item.id)
                return .handled
            }
            Button {
                editItem(item.id)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit text")
            .accessibilityIdentifier(TomIdentifiers.editItem(itemId: item.id))
            .focused($focused, equals: .itemEdit(item.id))
            .onKeyPress(.return) {
                editItem(item.id)
                return .handled
            }
        }
        .padding(.vertical, 4)
        // The four buttons again, by their help words, for a secondary
        // click anywhere on the row.
        .contextMenu {
            Button("Complete") { complete(item.id) }
            Button("Carry over") { carry(item.id) }
            Button(item.pinned ? "Unpin" : "Pin") { togglePin(item.id) }
            Divider()
            Button("Edit text") { editItem(item.id) }
        }
    }

    /// The open-card subtitle: new-vs-carried first, then `pinned` only
    /// when pinned, joined by " · ".
    private func itemSubtitle(_ item: ActionItem) -> String {
        var parts: [String] = [
            item.carriedFromId == nil ? "new" : "carried ×\(item.carryCount)",
        ]
        if item.pinned {
            parts.append("pinned")
        }
        return parts.joined(separator: " · ")
    }

    /// One meeting: summary, the subtitle line (`ymdHm · 30 min · meet`), a
    /// trailing pencil to say *editable* — and the whole row opens the
    /// **viewer**, where a past 1:1 is read; the pencil and the context
    /// menu's "Edit meeting" keep opening the **editor** directly. The
    /// EditFlow run settled the row's shape:
    /// wrapping the row in a `Button` merged its two `Text`s into the button
    /// leaf, so the row's words stopped surfacing on the `value` channel at
    /// all (a witnessed RED: ` · 30 min · meet` and `Sync #2` unseen while
    /// sibling-Text assertions passed beside them). The row therefore takes
    /// the queue's and people list's shape instead — an id'd, focusable body
    /// with its Texts as plain children, Return handled on the body, a tap
    /// gesture for the mouse — and the pencil is a real button *beside* it,
    /// the no-ancestor-id rule personRow learned.
    @ViewBuilder
    private func meetingRow(_ meeting: Meeting) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "person.2")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.summary)
                        .fontWeight(.medium)
                    Text(meetingSubtitleLine(meeting))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier(TomIdentifiers.meeting(meetingId: meeting.id))
            .focusable()
            .focused($focused, equals: .meeting(meeting.id))
            .onKeyPress(.return) {
                openMeeting(meeting.id)
                return .handled
            }
            .onTapGesture {
                openMeeting(meeting.id)
            }
            Button {
                editMeeting(meeting.id)
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Edit meeting")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Edit meeting") { editMeeting(meeting.id) }
        }
    }

    /// One done item: the strikethrough title, its `done` stamp
    /// line, and the reopen arrow. Same no-ancestor-id rule as an open row.
    @ViewBuilder
    private func doneItemRow(_ item: ActionItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text)
                    .strikethrough()
                    .foregroundStyle(.secondary)
                Text(doneSubtitle(item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                reopen(item.id)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help("Reopen")
            .accessibilityIdentifier(TomIdentifiers.reopen(itemId: item.id))
            .focused($focused, equals: .reopen(item.id))
            .onKeyPress(.return) {
                reopen(item.id)
                return .handled
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Reopen") { reopen(item.id) }
        }
    }

    private func doneSubtitle(_ item: ActionItem) -> String {
        if let doneAt = item.doneAt {
            return "done \(ymdHm(doneAt))"
        }
        return "done"
    }

    // MARK: - The actions the buttons, Return handlers, and walk all share

    /// Ruling M fulfilled: the record sheet lives here now — the loaded
    /// person already supplies the name its title needs, so presenting means
    /// naming the target, exactly as a meeting row names the editor's.
    private func presentRecord() {
        guard let person else { return }
        recordTarget = RecordTarget(id: person.id, personName: person.name)
    }

    private func editPerson() {
        model.presentPersonForm(editing: personId)
    }

    private func askArchive() {
        guard let person else { return }
        archiveTarget = ArchiveTarget(person)
    }

    /// Unarchiving used to mutate in silence; here it rides
    /// `restorePerson`, whose "Restored X" sentence keeps one model method
    /// answering in both places (cost if wrong: one sentence this screen did
    /// not use to show).
    private func restore() {
        do {
            try model.restorePerson(id: personId)
        } catch {
            model.publish("\(error)")
        }
    }

    private func complete(_ id: Int64) {
        do {
            try model.completeItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    private func carry(_ id: Int64) {
        do {
            try model.carryItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    private func togglePin(_ id: Int64) {
        guard let item = openItems.first(where: { $0.id == id }) else { return }
        do {
            try model.setItemPinned(id: id, pinned: !item.pinned)
        } catch {
            model.publish("\(error)")
        }
    }

    private func editItem(_ id: Int64) {
        guard let item = openItems.first(where: { $0.id == id }) else { return }
        itemEditTarget = ItemEditTarget(id: id, initialText: item.text, initialComment: item.comment ?? "")
    }

    /// The row's body — tap, Return, the walk's focus stop — opens the
    /// viewer, where a past 1:1 is read; the pencil and the context menu's
    /// "Edit meeting" call `editMeeting` and keep opening the editor
    /// directly. The meeting exists (the row guards it) and the person is on
    /// hand — the sheets themselves re-read the meeting on appear. The
    /// person's email rides the viewer's target: its email row prefills the
    /// compose To with it.
    private func openMeeting(_ id: Int64) {
        guard meetings.contains(where: { $0.id == id }), let person else { return }
        meetingViewTarget = MeetingEditTarget(
            id: id, personName: person.name, personEmail: person.email)
    }

    private func editMeeting(_ id: Int64) {
        guard meetings.contains(where: { $0.id == id }), let person else { return }
        meetingEditTarget = MeetingEditTarget(
            id: id, personName: person.name, personEmail: person.email)
    }

    /// The viewer's Edit door, fired when the viewer is gone: present the
    /// editor the viewer asked for, one sheet at a time.
    private func presentPendingMeetingEdit() {
        guard let pending = pendingMeetingEdit else { return }
        pendingMeetingEdit = nil
        meetingEditTarget = pending
    }

    private func reopen(_ id: Int64) {
        do {
            try model.reopenItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    /// Reload: the person, both item lists (done capped at twenty here,
    /// as it has always been), the meeting page, and the next
    /// booking — one read, one published sentence if it fails.
    private func reload() {
        do {
            person = try model.service.getPerson(id: personId)
            openItems = try model.service.listOpenItemsForPerson(personId: personId)
            doneItems = Array(try model.service.listDoneItemsForPerson(personId: personId).prefix(20))
            meetings = try model.service.listMeetings(personId: personId, offset: 0, limit: 20)
            nextEvent = try model.service.nextEventForPerson(personId: personId)
        } catch {
            model.publish("\(error)")
        }
    }
}

/// The meeting row's subtitle line — `ymdHm · 30 min · channel`, each part
/// only when the meeting carries it. At file scope so the meeting viewer's
/// header renders the very same sentence rather than a copy that could
/// drift from it.
func meetingSubtitleLine(_ meeting: Meeting) -> String {
    var line = ymdHm(meeting.occurredAt)
    if let duration = meeting.durationMin {
        line += " · \(duration) min"
    }
    if let channel = meeting.channel {
        line += " · \(channel)"
    }
    return line
}
