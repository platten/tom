import SwiftUI
import TomKit

/// The person detail — the old person screen ported: a toolbar (back, record,
/// edit, archive), the archived card with its Restore, the info card (cadence
/// line, email, next booking, notes), then the old app's three sections — open items
/// with their four buttons each, recent meetings whose rows open the editor,
/// and the done list's last twenty with a reopen each. Every sentence is
/// The old app's verbatim, including the emoji and the × in `carried ×n`.
///
/// The route is the old app's (the ledger's Ruling A): firing a due row or a people
/// row lands *here*, and the detail's back returns to the list — live pushed
/// this screen from both places, and the split detail reproduces that by
/// branching on `model.selectedPersonId` inside `PeopleView`. The name text
/// carries the `people` identifier so a wait for "the people section" answers
/// in either mode; it sits on the leaf because an ancestor's identifier
/// swallows an inner one (the Task 10 dump).
///
/// Record-meeting opens the Task 12 record sheet through this screen's own
/// hosting — the editor's `sheet(item:)` grammar, so the Ruling M placeholder
/// ("not wired yet") retires with this commit. The detail's archive asks
/// through the list's shared confirm sheet, and confirming
/// *backs out to the list* afterwards, because the old app's detail popped on a
/// successful archive rather than staying to show the archived card.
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
    /// The four sheets this screen can present; setting one presents it, as
    /// live's `Navigator.push`/dialog calls did.
    @State private var archiveTarget: ArchiveTarget?
    @State private var itemEditTarget: ItemEditTarget?
    @State private var meetingEditTarget: MeetingEditTarget?
    @State private var recordTarget: RecordTarget?
    @FocusState private var focused: FocusStop?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: FocusStop?
    #endif

    /// The walk's stops, in the order the body declares them: toolbar left to
    /// right (back, record, edit, then archive *or* the card's Restore), then
    /// each open item's four buttons, each meeting row, each done row's
    /// reopen.
    private enum FocusStop: Hashable {
        case back, record, edit, archive, unarchive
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
                        .font(.title)
                        .accessibilityIdentifier(TomIdentifiers.people)
                    toolbar(person)
                    #if DEBUG
                    // The walk's report, hidden while any sheet this screen
                    // presented is open — the sheet owns the walk meanwhile
                    // and carries its own report (one visible report only),
                    // including the person form, which the shell hosts above
                    // this view rather than here.
                    if archiveTarget == nil && itemEditTarget == nil
                        && meetingEditTarget == nil && recordTarget == nil
                        && !model.personFormPresented {
                        Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                            .foregroundStyle(.clear)
                            .accessibilityIdentifier(TomIdentifiers.focusReport)
                    }
                    #endif
                    if person.isArchived {
                        archivedCard
                    }
                    infoCard
                    section("Open items")
                    if openItems.isEmpty {
                        Text("Nothing open. 🎉")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(openItems, id: \.id) { openItemRow($0) }
                    section("Recent meetings")
                    if meetings.isEmpty {
                        Text("No meetings yet — log the first 1:1 with the button above.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(meetings, id: \.id) { meetingRow($0) }
                    section("Recently done")
                    if doneItems.isEmpty {
                        Text("Nothing completed yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(doneItems, id: \.id) { doneItemRow($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            reload()
            #if DEBUG
            walkedStop = focusStops.first
            focusToken = model.claimTestFocus()
            #endif
        }
        .onDisappear {
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
        }
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        .onChange(of: personId) { _, _ in
            // The container hands a new id without rebuilding the view when
            // it can; reload and re-park like a fresh appear.
            reload()
            #if DEBUG
            walkedStop = focusStops.first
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
        // Live's detail popped *after* a successful archive; the hook fires
        // on that success only, backing out to the list the way the pushed
        // route did (Ruling H).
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
        .sheet(item: $recordTarget) { target in
            RecordView(target: target, model: model)
        }
    }

    #if DEBUG
    /// The stops the walk visits, each only while the body drew it: archive
    /// while unarchived, Restore while archived, per-item and per-row stops
    /// while those rows exist.
    private var focusStops: [FocusStop] {
        var stops: [FocusStop] = [.back, .record, .edit]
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

    /// One hop: the stop after the walked one, wrapping — PeopleView's rule
    /// verbatim, including a vanished stop wrapping to the first.
    private func advanceWalk() {
        let stops = focusStops
        guard !stops.isEmpty else { return }
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    /// Each stop's report name — the very identifier its element carries,
    /// which is the string `TomAppSession.focus` walks toward.
    private func stopIdentifier(_ stop: FocusStop) -> String {
        switch stop {
        case .back: TomIdentifiers.personBack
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

    /// Fires the walked stop through the same private methods the buttons and
    /// Return handlers call — the walk replaces how a stop gets focus, never
    /// what it does.
    private func activateWalked() {
        switch walkedStop {
        case .back: back()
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
        case nil: break
        }
    }
    #endif

    /// The old app's AppBar trailing row plus the leading back arrow, drawn as a
    /// toolbar row at the head of the scroll: back first (walk's first stop),
    /// record, edit, and archive only while she is active.
    @ViewBuilder
    private func toolbar(_ person: Person) -> some View {
        HStack(spacing: 8) {
            Button {
                back()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help("Back")
            .accessibilityIdentifier(TomIdentifiers.personBack)
            .focused($focused, equals: .back)
            .onKeyPress(.return) {
                back()
                return .handled
            }
            Spacer()
            Button {
                presentRecord()
            } label: {
                Image(systemName: "calendar.badge.plus")
            }
            .buttonStyle(.borderless)
            .help("Record meeting")
            .accessibilityIdentifier(TomIdentifiers.recordMeeting)
            .focused($focused, equals: .record)
            .onKeyPress(.return) {
                presentRecord()
                return .handled
            }
            Button {
                editPerson()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit person")
            .accessibilityIdentifier(TomIdentifiers.editPerson)
            .focused($focused, equals: .edit)
            .onKeyPress(.return) {
                editPerson()
                return .handled
            }
            if !person.isArchived {
                Button {
                    askArchive()
                } label: {
                    Image(systemName: "archivebox")
                }
                .buttonStyle(.borderless)
                .help("Archive")
                .accessibilityIdentifier(TomIdentifiers.archivePerson)
                .focused($focused, equals: .archive)
                .onKeyPress(.return) {
                    askArchive()
                    return .handled
                }
            }
        }
    }

    /// The grey box live drew above everything else once archived: what it
    /// means, what it keeps, and the Restore that undoes it.
    @ViewBuilder
    private var archivedCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Archived — out of the queue")
                    .font(.headline)
                Text("History stays intact. Restore to put them back in the list.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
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
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }

    /// The info card: the old app's cadence line (`weekly · anchored 2026-…` with
    /// the team segment when there is one — a `CalendarDay`'s description is
    /// already the `YYYY-MM-DD` display form), the email line, the next
    /// booking when a feed has one, and the notes when there are any.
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
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
        }
    }

    private func cadenceLine(_ person: Person) -> String {
        var line = cadenceLabel(person.cadence)
        if let anchor = person.cadenceAnchor {
            line += " · anchored \(anchor)"
        }
        if let team = person.team {
            line += " · \(team)"
        }
        return line
    }

    /// The old app's section headings, one voice for all three.
    private func section(_ title: String) -> some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .padding(.top, 4)
    }

    /// One open item: title and the old app's state line (`new`, `carried ×n`,
    /// `pinned`, joined by " · "), then the four buttons the card had. No
    /// identifier on the body — live's open card carried no key and nothing
    /// waits on it; the buttons keep their own ids because no ancestor
    /// overrides them.
    @ViewBuilder
    private func openItemRow(_ item: ActionItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text)
                Text(itemSubtitle(item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                complete(item.id)
            } label: {
                Image(systemName: "checkmark")
            }
            .buttonStyle(.borderless)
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
    }

    /// The old app's open-card subtitle: new-vs-carried first, then `pinned` only
    /// when pinned, joined the way its list-of-parts `join(' · ')` was.
    private func itemSubtitle(_ item: ActionItem) -> String {
        var parts: [String] = [
            item.carriedFromId == nil ? "new" : "carried ×\(item.carryCount)",
        ]
        if item.pinned {
            parts.append("pinned")
        }
        return parts.joined(separator: " · ")
    }

    /// One meeting: live's ListTile — summary, the subtitle line the old app built
    /// (`ymdHm · 30 min · meet`), a trailing pencil to say *editable* — and
    /// the whole row opens the editor. The EditFlow run settled the shape:
    /// wrapping the row in a `Button` merged its two `Text`s into the button
    /// leaf, so the row's words stopped surfacing on the `value` channel at
    /// all (the Task 11 RED: ` · 30 min · meet` and `Sync #2` unseen while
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
                    Text(meetingSubtitle(meeting))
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
                openMeeting(meeting.id)
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Edit meeting")
        }
        .padding(.vertical, 4)
    }

    private func meetingSubtitle(_ meeting: Meeting) -> String {
        var line = ymdHm(meeting.occurredAt)
        if let duration = meeting.durationMin {
            line += " · \(duration) min"
        }
        if let channel = meeting.channel {
            line += " · \(channel)"
        }
        return line
    }

    /// One done item: the strikethrough title the old app drew, its `done` stamp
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
    }

    private func doneSubtitle(_ item: ActionItem) -> String {
        if let doneAt = item.doneAt {
            return "done \(ymdHm(doneAt))"
        }
        return "done"
    }

    // MARK: - The actions the buttons, Return handlers, and walk all share

    private func back() {
        model.showPersonList()
    }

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

    /// Live's detail unarchive mutated silently; here it rides
    /// `restorePerson`, whose "Restored X" sentence keeps one model method
    /// answering in both places (ledger ruling — cost if wrong: one snack
    /// the live app did not show).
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
        itemEditTarget = ItemEditTarget(id: id, initialText: item.text)
    }

    private func openMeeting(_ id: Int64) {
        // The row exists (the old app guarded on the meeting too) and the person is
        // on hand — the editor itself re-reads the meeting on appear.
        guard meetings.contains(where: { $0.id == id }), let person else { return }
        meetingEditTarget = MeetingEditTarget(id: id, personName: person.name)
    }

    private func reopen(_ id: Int64) {
        do {
            try model.reopenItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    /// The old app's `_load`: the person, both item lists (done capped at twenty
    /// here, the way its `take(20)` did), the meeting page, and the next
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
