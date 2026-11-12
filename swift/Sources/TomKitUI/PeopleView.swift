import SwiftUI
import TomKit

/// The people list — the old home screen's `_PeopleSection` ported: a heading,
/// its empty sentence, one row per active person (avatar, name, the cadence
/// line the old app built — `cadenceLabel · n open items` plus the email when there
/// is one), and an archived section that only exists while someone is in it,
/// collapsed to its promise and opened by the toggle to rows with Restore
/// buttons. The sentences are the old app's verbatim; the avatar is its HSL circle
/// read as SwiftUI's HSB at the same numbers. Since Task 11 this view is also
/// the people pane's *container*: with a person selected the pane shows
/// `PersonDetailView` instead of the list (Ruling A's route), and the list
/// is what that screen's back button returns to.
///
/// Two departures the ledger owns. Live's active rows carried no key and no
/// archive trigger — archiving lived on the pushed person screen — so a row
/// here is identified (`person-*`, New) and carries an archive button that
/// asks first, through the same confirm sheet live's screen showed. And the
/// list refreshes on `dataRevision`, not on a shared screen's `_refresh`:
/// the split view gave the queue its own half, so the one counter the model
/// bumps after any write is what keeps both halves agreeing.
///
/// Focus is the queue's contract with one SDK truth bolted on: the stops
/// follow the body's declaration order (row, its archive button, the toggle,
/// archived rows and their restores, the add button); a keyboard user walks
/// them with Tab and Return fires the focused stop — rows open the person
/// (live's tap), buttons do their button's work. But after a programmatic
/// split navigation this SDK refuses every focus write a detail makes (the
/// ledger's Task 10 spikes: `@FocusState` writes and `.defaultFocus` alike
/// read back nil while the rail holds first responder), so this view makes
/// no focus grab at all — Tab reaches every stop through full keyboard
/// access regardless, and `@FocusState` mirrors whatever focus really is.
/// The debug router instead walks a *logical* pointer (a plain `@State`)
/// that onAppear parks on the first stop, reports it as invisible AX text
/// (`TomIdentifiers.focusReport`) so tests can read where the walk stands,
/// and fires the walked stop's real action on the activation counter — the
/// same code the button and the Return handler run.
///
/// One layout rule the Task 10 hierarchy dump forced: an ancestor's
/// `.accessibilityIdentifier` overrides an inner button's own identifier, so
/// each row's id'd drill-in button and its archive/restore button are
/// *siblings* — otherwise `archive-person` and `restore-*` would answer only
/// as the row's id.
@MainActor
public struct PeopleView: View {
    private let model: AppModel

    @State private var active: [Person] = []
    @State private var archived: [Person] = []
    @State private var openCounts: [Int64: Int] = [:]
    @State private var showArchived = false
    /// Whose archive the sheet is asking about; setting it is what presents
    /// the sheet, exactly as live's row-of-buttons `_archive` opened it.
    @State private var archiveTarget: ArchiveTarget?
    @FocusState private var focused: FocusStop?
    #if DEBUG
    /// The router claim held while this screen is visible — see `AppModel`'s
    /// debug router. Release hands the walk to whatever was under this
    /// screen; a sheet that claimed later owns it until it dismisses.
    @State private var focusToken: UUID?
    /// Where the debug walk stands — logical, not real focus (the header
    /// tells why), and deliberately *not* the `@FocusState`: its value
    /// mirrors AppKit's answer, which on this SDK answers nothing.
    @State private var walkedStop: FocusStop?
    #endif

    /// The loop's stops, in the order the body declares them.
    private enum FocusStop: Hashable {
        case person(Int64)
        case archive(Int64)
        case toggle
        case archived(Int64)
        case restore(Int64)
        case add
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        // Ruling A's route: live pushed the person screen from both the queue
        // and this list, so a selected person takes the whole pane — the list
        // is what the detail's back button returns to. Both halves vend the
        // `people` identifier, so "we are in the people section" answers in
        // either mode.
        if let personId = model.selectedPersonId {
            PersonDetailView(model: model, personId: personId)
        } else {
            peopleList
        }
    }

    @ViewBuilder
    private var peopleList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("People")
                    .font(.title)
                    .accessibilityIdentifier(TomIdentifiers.people)
                #if DEBUG
                // The debug walk's report line (`TomIdentifiers.focusReport`):
                // invisible through a clear foreground — the Task 10 walk run
                // proved `.opacity(0)` deletes the element from the AX
                // hierarchy outright (the report query found no match at
                // all), while a clear color empties only the drawing and
                // leaves AX vending the value — `FOCUS <stop identifier>`
                // names where the walk stands, `FOCUS none` before it
                // starts. The stop's identifier is exactly the element's
                // own, which is what `TomAppSession.focus` walks toward.
                // Held back while any sheet above this list is open — one
                // this list presented, or the person form the shell hosts
                // over the whole pane: the sheet owns the walk meanwhile and
                // carries its own report, and two visible `focus-report`
                // values would leave a test reading whichever one AX happens
                // to answer first.
                if archiveTarget == nil && !model.personFormPresented {
                    Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
                if active.isEmpty {
                    Text("No people yet — add your first report below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(active, id: \.id) { personRow($0) }
                if !archived.isEmpty {
                    archivedSection
                }
                Button {
                    model.presentPersonForm()
                } label: {
                    Label("Add person", systemImage: "plus")
                }
                .accessibilityIdentifier(TomIdentifiers.addPerson)
                .focused($focused, equals: .add)
                .onKeyPress(.return) {
                    model.presentPersonForm()
                    return .handled
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            reload()
            #if DEBUG
            // The walk starts at the first visible stop — the logical twin
            // of "the screen takes focus where a user would expect it", kept
            // as `@State` because no focus write lands here (the header).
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
        .onChange(of: model.testFocusTick) { _, _ in
            // The debug walk: only the topmost claimer moves, so a sheet
            // open on top of this list answers the hop instead of it. In
            // release the tick never changes and this never runs.
            #if DEBUG
            if let focusToken, model.isTestFocusOwner(focusToken) {
                advanceWalk()
            }
            #endif
        }
        .onChange(of: model.testActivateTick) { _, _ in
            // The walk's fire: the owner runs its walked stop's real action
            // (the same code the button and Return handler run).
            #if DEBUG
            if let focusToken, model.isTestFocusOwner(focusToken) {
                activateWalked()
            }
            #endif
        }
        .sheet(item: $archiveTarget) { target in
            ArchiveConfirmView(target: target, model: model)
        }
    }

    #if DEBUG
    /// The stops the debug walk visits, in the order the body declares them
    /// and only while each exists: the toggle (and with it the archived
    /// rows and restores) is in the walk exactly while someone is archived
    /// and open respectively — a hop must never land on a control the body
    /// did not draw.
    private var focusStops: [FocusStop] {
        var stops: [FocusStop] = []
        for person in active {
            stops.append(.person(person.id))
            stops.append(.archive(person.id))
        }
        if !archived.isEmpty {
            stops.append(.toggle)
            if showArchived {
                for person in archived {
                    stops.append(.archived(person.id))
                    stops.append(.restore(person.id))
                }
            }
        }
        stops.append(.add)
        return stops
    }

    /// One hop: the stop after the walked one, wrapping — the same list a
    /// Tab user walks, kept here as an ordered list because the debug walk
    /// needs the order and Tab cannot give it on this machine.
    private func advanceWalk() {
        let stops = focusStops
        guard !stops.isEmpty else { return }
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    /// The stop's report name — the very identifier its on-screen element
    /// carries, because that is the string `TomAppSession.focus` walks
    /// toward. The archive button's identifier is shared across rows (the
    /// PersonFlow header's note), so `.archive` names it without an id.
    private func stopIdentifier(_ stop: FocusStop) -> String {
        switch stop {
        case .person(let id): TomIdentifiers.person(personId: id)
        case .archive: TomIdentifiers.archivePerson
        case .toggle: TomIdentifiers.toggleArchived
        case .archived(let id): TomIdentifiers.archived(personId: id)
        case .restore(let id): TomIdentifiers.restore(personId: id)
        case .add: TomIdentifiers.addPerson
        }
    }

    /// Fires the walked stop — each case the same call its button's action
    /// and its `onKeyPress` handler make; the walk replaces *how the stop
    /// gets focus*, never *what the stop does*.
    private func activateWalked() {
        switch walkedStop {
        case .person(let id):
            model.showPerson(id: id)
        case .archive(let id):
            guard let person = active.first(where: { $0.id == id }) else { return }
            archiveTarget = ArchiveTarget(person)
        case .toggle:
            showArchived.toggle()
        case .archived(let id):
            model.showPerson(id: id)
        case .restore(let id):
            do {
                try model.restorePerson(id: id)
            } catch {
                model.publish("\(error)")
            }
        case .add:
            model.presentPersonForm()
        case nil:
            break
        }
    }
    #endif

    /// One active person. Her row opens her through every channel a user has
    /// — mouse, Return and VoiceOver activation all call `showPerson`, the
    /// same move the queue's rows make — on the queue's two-node shape: the
    /// visible row stays plain (no accessibility modifiers, so her name and
    /// cadence line stay individually readable — an identified button element
    /// folds every text inside or beneath it into one merged label, witnessed
    /// across Button-over-the-row and identified-container shapes alike) and
    /// a colorless Button *behind* it carries the identifier, the focus stop,
    /// Return and the activation. Her archive button is a *sibling* of the
    /// row, not its child — an ancestor's identifier would otherwise swallow
    /// `archive-person` (the Task 10 dump) — but the walk still reaches the
    /// row first and her button one hop after it.
    @ViewBuilder
    private func personRow(_ person: Person) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                avatar(person)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                    Text(subtitle(person))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                model.showPerson(id: person.id)
            }
            .background {
                Button {
                    model.showPerson(id: person.id)
                } label: {
                    Color.clear
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($focused, equals: .person(person.id))
                .onKeyPress(.return) {
                    model.showPerson(id: person.id)
                    return .handled
                }
                .accessibilityIdentifier(TomIdentifiers.person(personId: person.id))
            }
            Button {
                archiveTarget = ArchiveTarget(person)
            } label: {
                Image(systemName: "archivebox")
            }
            .buttonStyle(.borderless)
            .help("Archive")
            .accessibilityIdentifier(TomIdentifiers.archivePerson)
            .focused($focused, equals: .archive(person.id))
            .onKeyPress(.return) {
                archiveTarget = ArchiveTarget(person)
                return .handled
            }
        }
        .padding(.vertical, 4)
    }

    /// The archived section — the old app's only-when-someone-is-in-it shape: the
    /// counted heading, the toggle whose tooltip says which way it goes, and
    /// either the collapsed promise or the rows it hides.
    @ViewBuilder
    private var archivedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Archived (\(archived.count))")
                    .font(.headline)
                Button {
                    showArchived.toggle()
                } label: {
                    Image(systemName: showArchived ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless)
                .help(showArchived ? "Hide archived" : "Show archived")
                .accessibilityIdentifier(TomIdentifiers.toggleArchived)
                .focused($focused, equals: .toggle)
                .onKeyPress(.return) {
                    showArchived.toggle()
                    return .handled
                }
            }
            if showArchived {
                ForEach(archived, id: \.id) { archivedRow($0) }
            } else {
                Text("Out of the queue, but every meeting and item stays searchable. Open the list to restore someone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// One archived person: the grey name the old app drew, its cadence line without
    /// an email segment (his rows never carried one), and the Restore button
    /// that is the section's whole purpose. The row is the active row's
    /// two-node shape — plain readable visuals over a colorless drill-in
    /// button — and the same sibling split applies, so `restore-*` answers as
    /// itself and not as the row's id.
    @ViewBuilder
    private func archivedRow(_ person: Person) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                        .foregroundStyle(.secondary)
                    Text("\(cadenceLabel(person.cadence)) · \(openCounts[person.id] ?? 0) open items")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                model.showPerson(id: person.id)
            }
            .background {
                Button {
                    model.showPerson(id: person.id)
                } label: {
                    Color.clear
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($focused, equals: .archived(person.id))
                .onKeyPress(.return) {
                    model.showPerson(id: person.id)
                    return .handled
                }
                .accessibilityIdentifier(TomIdentifiers.archived(personId: person.id))
            }
            Button("Restore") {
                do {
                    try model.restorePerson(id: person.id)
                } catch {
                    model.publish("\(error)")
                }
            }
            .accessibilityIdentifier(TomIdentifiers.restore(personId: person.id))
            .focused($focused, equals: .restore(person.id))
            .onKeyPress(.return) {
                do {
                    try model.restorePerson(id: person.id)
                } catch {
                    model.publish("\(error)")
                }
                return .handled
            }
        }
        .padding(.vertical, 4)
    }

    /// The old app's `CircleAvatar`: the seed wrapped into a hue the way its
    /// `((seed % 360) + 360) % 360` does (a negative seed stays in the wheel),
    /// at the same saturation and lightness, carrying the capitalized initial.
    private func avatar(_ person: Person) -> some View {
        let hue = Double((person.colorSeed % 360 + 360) % 360) / 360
        return Text(String(person.name.prefix(1)).uppercased())
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Circle().fill(Color(hue: hue, saturation: 0.5, brightness: 0.55)))
    }

    /// The old app's row subtitle: cadence and open items, with the email segment
    /// only when the person has one — the same null test the old app ran.
    private func subtitle(_ person: Person) -> String {
        var line = "\(cadenceLabel(person.cadence)) · \(openCounts[person.id] ?? 0) open items"
        if let email = person.email {
            line += " · \(email)"
        }
        return line
    }

    /// Everyone, both halves, and everyone's open count — the old app's single
    /// `_refresh` read the whole list to count everyone; the same read lives
    /// here because the archived rows show counts too.
    private func reload() {
        do {
            let all = try model.service.listPeople(includeArchived: true)
            active = all.filter { !$0.isArchived }
            archived = all.filter(\.isArchived)
            var counts: [Int64: Int] = [:]
            for person in all {
                counts[person.id] = Int(try model.service.openItemCount(personId: person.id))
            }
            openCounts = counts
        } catch {
            model.publish("\(error)")
        }
    }
}

/// Who the confirm sheet is asking about — a person reduced to what the sheet
/// reads, so the sheet holds no live `Person` and no service call.
@MainActor
struct ArchiveTarget: Identifiable {
    let id: Int64
    let name: String

    init(_ person: Person) {
        id = person.id
        name = person.name
    }
}

/// The confirm sheet — the old person screen's `_archive` dialog word for word:
/// it names the person, promises the history survives, and only its
/// `confirm-archive` button acts. It opens with focus on Cancel (the ledger's
/// sheet rule: a sheet focuses its safe first stop, so the Tab walk starts
/// from a known place and one hop reaches the answer that changes something),
/// and Escape is Cancel's too — live's dialog dismissed on the barrier for
/// the same reason. The list and the detail both present it; `onConfirmed`
/// is how the detail backs out the way live's pushed screen popped, and the
/// list leaves it the quiet default.
@MainActor
struct ArchiveConfirmView: View {
    let target: ArchiveTarget
    private let model: AppModel
    /// Runs only after a *successful* archive — live's detail popped behind a
    /// successful archive and returned without popping when the write threw,
    /// so a failed archive must not fire the hook.
    private var onConfirmed: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedStop: FocusedStop?
    #if DEBUG
    /// The router claim this sheet makes *above* the list that presented it:
    /// the sheet appears later, so its claim is on top, the walk descends
    /// into it, and dismissing releases the walk back to the list.
    @State private var focusToken: UUID?
    /// The sheet's own logical walk position — the list's header tells why
    /// this is plain `@State` and not the `@FocusState`. Sheets appear in
    /// their own layer, so their focus writes do land (the form proves it),
    /// yet the *walk* still rides the logical pointer for one consistent
    /// protocol: the list and its sheet report the same way and advance
    /// the same way, whichever is the topmost owner.
    @State private var walkedStop: FocusedStop?
    #endif

    private enum FocusedStop: Hashable {
        case cancel, confirm
    }

    init(target: ArchiveTarget, model: AppModel, onConfirmed: @escaping @MainActor () -> Void = {}) {
        self.target = target
        self.model = model
        self.onConfirmed = onConfirmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Archive \(target.name)?")
                .font(.headline)
            Text("They leave the due queue and the people list, but every meeting, item and note stays — and stays searchable.")
                .foregroundStyle(.secondary)
            #if DEBUG
            // The sheet's report line while it owns the walk — same shape
            // and same clear-foreground invisibility as the list's
            // (`TomIdentifiers.focusReport`, whose comment tells why clear
            // and not opacity), and it replaces the list's because the list
            // hides its own while a sheet it presented is open.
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
                Button("Archive") {
                    confirm()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(TomIdentifiers.confirmArchive)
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
            // The walk parks on the sheet's first declared stop — the logical
            // twin of the real Cancel focus the line above asks AppKit for.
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
    /// One hop between the sheet's two buttons, in the order the body
    /// declares them — the same wrap the list's walk uses, at two stops.
    private func advanceWalk() {
        let stops: [FocusedStop] = [.cancel, .confirm]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    /// The report name of each stop. Confirm answers as its own identifier
    /// (`confirm-archive`, what a test walks toward); Cancel has no AX
    /// identifier of its own — Escape and a real click are its channels —
    /// so it reports under the word a reader would say, which no test
    /// walks toward.
    private func stopIdentifier(_ stop: FocusedStop) -> String {
        switch stop {
        case .cancel: "cancel"
        case .confirm: TomIdentifiers.confirmArchive
        }
    }

    /// Fires the walked stop — Cancel dismisses (its button's call), Confirm
    /// runs the sheet's own `confirm`, the same call its button and its
    /// Return handler make.
    private func activateWalked() {
        switch walkedStop {
        case .cancel: dismiss()
        case .confirm: confirm()
        case nil: break
        }
    }
    #endif

    /// Live's order: the dialog has already gone (its pop was the dismiss),
    /// and only then does the flag flip — an error lands as one published
    /// sentence, which is where this app puts live's `showError`, and live's
    /// detail stayed put on that error, so the presenter's hook (`onConfirmed`
    /// — the detail's back-out) waits for the success.
    private func confirm() {
        dismiss()
        do {
            try model.archivePerson(id: target.id)
        } catch {
            model.publish("\(error)")
            return
        }
        onConfirmed()
    }
}
