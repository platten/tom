import SwiftUI
import TomKit

/// The people list: a heading,
/// its empty sentence, one row per active person (avatar, name, the cadence
/// line — `cadenceLabel · n open items` plus the email when there
/// is one), and an archived section that only exists while someone is in it,
/// collapsed to its promise and opened by the toggle to rows with Restore
/// buttons. The sentences are long-standing tested prose; the avatar is the
/// old HSL circle read as SwiftUI's HSB at the same numbers.
///
/// The People screen is two panes beside the sidebar — the list, and the
/// selected person's detail (`PersonDetailView`) or an empty state when
/// nobody is selected — so the window reads as three columns. It used to be
/// Ruling A's pushed route: a selected person took the whole pane and a back
/// arrow returned to the list; now the list stays and selection *is* the
/// navigation. `AppModel.selectedPersonId` is the one source of truth: the
/// list's selection binds it, a due row or a search hit sets it through
/// `showPerson`, and archiving from the detail clears it through
/// `showPersonList`. The panes live inside the shell's two-column split
/// rather than as a third `NavigationSplitView` column, so the sidebar, its
/// identifiers and every other screen are untouched by People's shape.
///
/// Two departures from the shape this screen replaces. Its active rows
/// historically carried no key and no archive trigger — archiving lived on
/// the person screen one push deeper — so a row here is identified
/// (`person-*`, New) and carries an archive button that asks first, through
/// the same confirm sheet that screen showed. And the list refreshes on
/// `dataRevision`, not on a shared screen's reload: the split view gave the
/// queue its own half, so the one counter the model bumps after any write is
/// what keeps both halves agreeing.
///
/// Focus is the queue's contract with one SDK truth bolted on: the stops
/// follow the body's declaration order (row, its archive button, the toggle,
/// archived rows and their restores, the add button); a keyboard user walks
/// them with Tab and Return fires the focused stop — rows open the person
/// (the tap that has always opened them), buttons do their button's work.
/// But after a programmatic
/// split navigation this SDK refuses every focus write a detail makes (the
/// spikes that proved it: `@FocusState` writes and `.defaultFocus` alike
/// read back nil while the rail holds first responder), so this view makes
/// no focus grab at all — Tab reaches every stop through full keyboard
/// access regardless, and `@FocusState` mirrors whatever focus really is.
/// The debug router instead walks a *logical* pointer (a plain `@State`)
/// that onAppear parks on the first stop, reports it as invisible AX text
/// (`TomIdentifiers.focusReport`) so tests can read where the walk stands,
/// and fires the walked stop's real action on the activation counter — the
/// same code the button and the Return handler run.
///
/// One layout rule the hierarchy dumps forced: an ancestor's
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
    /// the sheet.
    @State private var archiveTarget: ArchiveTarget?
    @Bindable private var bindableModel: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: FocusStop?
    #if DEBUG
    /// Where the debug walk stands — logical, not real focus (the header
    /// tells why), and deliberately *not* the `@FocusState`: its value
    /// mirrors AppKit's answer, which on this SDK answers nothing. The
    /// screen's claim rides `FocusWalkModifier`; a sheet that claimed later
    /// owns the walk until it dismisses.
    @State private var walkedStop: FocusStop?
    /// The walk claim this screen took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this screen owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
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
        self._bindableModel = Bindable(model)
    }

    public var body: some View {
        HStack(spacing: 0) {
            peopleList
                .frame(width: 280)
            Divider()
            Group {
                if let personId = model.selectedPersonId {
                    PersonDetailView(model: model, personId: personId)
                } else {
                    ContentUnavailableView(
                        "No one selected",
                        systemImage: "person.crop.circle",
                        description: Text("Choose someone from the list.")
                    )
                    .navigationTitle("People")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The list pane: a header naming the screen (the `people` identifier
    /// rides this leaf, so "we are in the people section" answers whoever is
    /// selected), the rows in a selectable List, and the add button in a
    /// bottom bar — where the empty line ("…add your first report below.")
    /// has always pointed.
    @ViewBuilder
    private var peopleList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("People")
                    .font(.headline)
                    .accessibilityIdentifier(TomIdentifiers.people)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            #if DEBUG
            .overlay(alignment: .topLeading) {
                walkHost
            }
            #endif
            List(selection: $bindableModel.selectedPersonId) {
                if active.isEmpty {
                    Text("No people yet — add your first report below.")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
                ForEach(active, id: \.id) { person in
                    personRow(person)
                        .tag(person.id)
                }
                if !archived.isEmpty {
                    archivedSection
                }
            }
            .listStyle(.inset)
            .animation(reduceMotion ? nil : .smooth, value: active.map(\.id))
            .animation(reduceMotion ? nil : .smooth, value: showArchived)
            Divider()
            HStack {
                Button {
                    model.presentPersonForm()
                } label: {
                    Label("Add person", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(TomIdentifiers.addPerson)
                .focused($focused, equals: .add)
                .onKeyPress(.return) {
                    model.presentPersonForm()
                    return .handled
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear {
            reload()
        }
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        .sheet(item: $archiveTarget) { target in
            ArchiveConfirmView(target: target, model: model)
        }
    }

    #if DEBUG
    /// The list's walk and its report, hosted on a view that exists only
    /// while nobody is selected. With a person selected the detail beside
    /// the list owns the walk, and two panes appearing in the same pass
    /// (a due row's deep link) would otherwise race for the top claim; this
    /// host makes the owner a function of the selection instead — it
    /// appears (claiming, parked on the first stop) when the selection
    /// clears and disappears (releasing) when a person is chosen, exactly
    /// the lifetime the list had when the detail replaced it.
    @ViewBuilder
    private var walkHost: some View {
        if model.selectedPersonId == nil {
            ZStack {
                // The debug walk's report line (`TomIdentifiers.focusReport`):
                // invisible through a clear foreground — the walk run that
                // proved `.opacity(0)` deletes the element from the AX
                // hierarchy outright, while a clear color empties only the
                // drawing and leaves AX vending the value — `FOCUS <stop
                // identifier>` names where the walk stands. Held back while
                // any sheet above this list is open — one this list
                // presented, or the person form the shell hosts over the
                // whole pane: the sheet owns the walk meanwhile and carries
                // its own report.
                if archiveTarget == nil && !model.personFormPresented, isWalkOwner {
                    Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
            }
            .allowsHitTesting(false)
            .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { focusStops }, walked: $walkedStop, token: $walkToken) { stop in
                activate(stop)
            }
        }
    }
    #endif

    #if DEBUG
    /// The stops the debug walk visits, in the order the body declares them
    /// and only while each exists: the toggle (and with it the archived
    /// rows and restores) is in the walk exactly while someone is archived
    /// and open respectively — a hop must never land on a control the body
    /// did not draw. The add button is always last, so this list is never
    /// empty and the walk always has somewhere to stand.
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

    /// Fires a stop — each case the same call its button's action
    /// and its `onKeyPress` handler make; the walk replaces *how the stop
    /// gets focus*, never *what the stop does*.
    private func activate(_ stop: FocusStop) {
        switch stop {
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
        }
    }
    #endif

    /// One active person. The row opens them through every channel a user
    /// has — mouse, Return and VoiceOver activation all call `showPerson`,
    /// the same move the queue's rows make — on the queue's two-node shape:
    /// the visible row stays plain (no accessibility modifiers, so the name
    /// and cadence line stay individually readable — an identified button
    /// element folds every text inside or beneath it into one merged label,
    /// witnessed across Button-over-the-row and identified-container shapes
    /// alike) and a colorless Button *behind* it carries the identifier, the
    /// focus stop, Return and the activation. The archive button is a
    /// *sibling* of the row, not its child — an ancestor's identifier would
    /// otherwise swallow `archive-person` (the hierarchy dumps proved it) —
    /// but the walk still reaches the row first and the button one hop after
    /// it.
    @ViewBuilder
    private func personRow(_ person: Person) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                PersonAvatar(name: person.name, colorSeed: person.colorSeed)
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
        .contextMenu {
            Button("Archive…") { archiveTarget = ArchiveTarget(person) }
        }
    }

    /// The archived section — the only-when-someone-is-in-it shape: the
    /// counted heading, the toggle whose tooltip says which way it goes, and
    /// either the collapsed promise or the rows it hides.
    @ViewBuilder
    private var archivedSection: some View {
        // Separate List rows, not one stacked row: the heading, then the
        // promise or the archived people themselves, each archived row
        // selectable on its own.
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
        .padding(.top, 8)
        .selectionDisabled()
        if showArchived {
            ForEach(archived, id: \.id) { person in
                archivedRow(person)
                    .tag(person.id)
            }
        } else {
            Text("Out of the queue, but every meeting and item stays searchable. Open the list to restore someone.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .selectionDisabled()
        }
    }

    /// One archived person: the grey name, its cadence line without
    /// an email segment (archived rows never carried one), and the Restore button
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
            .buttonStyle(.borderless)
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

    /// The row subtitle: cadence and open items, with the email segment
    /// only when the person has one — the same null test it has always run.
    private func subtitle(_ person: Person) -> String {
        var line = "\(cadenceLabel(person.cadence)) · \(openCounts[person.id] ?? 0) open items"
        if let email = person.email {
            line += " · \(email)"
        }
        return line
    }

    /// Everyone, both halves, and everyone's open count — one read of the
    /// whole list counts everyone, as it always did; the same read lives
    /// here because the archived rows show counts too. The counts ride one
    /// `list_open_items` read grouped by person, not a per-person call —
    /// the same rows the per-person count would have answered with.
    private func reload() {
        do {
            let all = try model.service.listPeople(includeArchived: true)
            active = all.filter { !$0.isArchived }
            archived = all.filter(\.isArchived)
            var counts: [Int64: Int] = [:]
            for item in try model.service.listOpenItems() {
                counts[item.personId, default: 0] += 1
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

/// The confirm sheet — word for word the dialog this screen replaces asked:
/// it names the person, promises the history survives, and only its
/// `confirm-archive` button acts. It opens with focus on Cancel (the sheet
/// rule: a sheet focuses its safe first stop, so the Tab walk starts
/// from a known place and one hop reaches the answer that changes something),
/// and Escape is Cancel's too — the old dialog dismissed on the barrier for
/// the same reason. The list and the detail both present it; `onConfirmed`
/// is how the detail backs out after a successful archive, and the list
/// leaves it the quiet default.
@MainActor
struct ArchiveConfirmView: View {
    let target: ArchiveTarget
    private let model: AppModel
    /// Runs only after a *successful* archive — the detail this screen
    /// replaces popped behind a successful archive and stayed put when the
    /// write threw, so a failed archive must not fire the hook.
    private var onConfirmed: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedStop: FocusedStop?
    #if DEBUG
    /// The sheet's own logical walk position — the list's header tells why
    /// this is plain `@State` and not the `@FocusState`. Sheets appear in
    /// their own layer, so their focus writes do land (the form proves it),
    /// yet the *walk* still rides the logical pointer for one consistent
    /// protocol: the list and its sheet report the same way and advance
    /// the same way, whichever is the topmost owner. `FocusWalkModifier`
    /// makes this sheet's claim *above* the list that presented it — the
    /// sheet appears later, so its claim is on top, the walk descends into
    /// it, and dismissing releases the walk back to the list.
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

    init(target: ArchiveTarget, model: AppModel, onConfirmed: @escaping @MainActor () -> Void = {}) {
        self.target = target
        self.model = model
        self.onConfirmed = onConfirmed
    }

    var body: some View {
        ConfirmSheet(
            systemImage: "archivebox.circle.fill",
            title: "Archive \(target.name)?",
            message: "They leave the due queue and the people list, but every meeting, item and note stays — and stays searchable."
        ) {
            #if DEBUG
            // The sheet's report line while it owns the walk — same shape
            // and same clear-foreground invisibility as the list's
            // (`TomIdentifiers.focusReport`, whose comment tells why clear
            // and not opacity), and it replaces the list's because the list
            // hides its own while a sheet it presented is open.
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
                Button("Archive", role: .destructive) {
                    confirm()
                }
                .accessibilityIdentifier(TomIdentifiers.confirmArchive)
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
    /// The walk's two buttons, in the order the body declares them — the
    /// same wrap the list's walk uses, at two stops.
    private static let walkStops: [FocusedStop] = [.cancel, .confirm]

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

    /// Fires a stop — Cancel dismisses (its button's call), Confirm
    /// runs the sheet's own `confirm`, the same call its button and its
    /// Return handler make.
    private func activate(_ stop: FocusedStop) {
        switch stop {
        case .cancel: dismiss()
        case .confirm: confirm()
        }
    }
    #endif

    /// The dialog-first order: the dialog has already gone (dismiss lands
    /// before the write), and only then does the flag flip — an error lands
    /// as one published sentence, and the screen this replaced stayed put on
    /// that error, so the presenter's hook (`onConfirmed` — the detail's
    /// back-out) waits for the success.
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
