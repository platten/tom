import SwiftUI
import TomKit

/// The due queue — the screen the window opens on: a counted heading, an
/// empty sentence, and one card per `DueEntry`: name, a subtitle of
/// last-met/due (plus the booked event once a feed has their next 1:1), a
/// trailing severity, and Catch Up and Dismiss actions. Catch Up presents
/// the record sheet for that person; Dismiss skips the due slot. The
/// sentences are long-standing tested prose; the colors are the
/// red/orange/blue-grey severity ramp, which reads here as ordinary label
/// tints rather than per-style overrides.
///
/// The two decisions this screen's route has always made travel differently
/// here. Opening a person was a pushed route; the native shell has no route,
/// so firing a row calls `AppModel.showPerson` — select People and carry the
/// person id (`selectedPersonId`, which `PeopleView` reads). And the ⌘R this
/// screen has always answered is claimed for exactly as long as this screen
/// is up — the router's last-claim-wins rule hands the command back to the
/// shell's floor when the screen goes away, exactly as a claim/release pair
/// has always worked.
///
/// Focus is the queue's own: the first row takes keyboard focus on appear,
/// and Return fires the focused row. That is a deliberate contract with the
/// flow tests — no synthesized click reaches this app's window contents on
/// this machine (`TomAppSession` records the runs), so a row is pressed by
/// typing at it, and a list you can walk with arrows and press with Return
/// is what a keyboard-first macOS queue would offer a user anyway. The
/// debug walk joins the queue's own focus with the app-wide one (SearchView's
/// protocol): the stops are the feed-problem card while it is shown — above
/// the heading, first in focus order, exactly where the card has always sat
/// — the undo card while a copy exists beside the database, then
/// the queue's rows, rebuilt each hop because a settled feed pass moves
/// people in and out from underneath a walk that had counted the old set,
/// and a stop's activation is that stop's real action: the card's deep link
/// to the feeds tab, a row's Return handler.
@MainActor
public struct DueView: View {
    private let model: AppModel

    @State private var entries: [DueEntry] = []
    @State private var nextEvents: [Int64: CalendarEvent] = [:]
    /// The queued people who have a stored (booked) event row — a feed's or
    /// a hand-made local one. The severity's booked answer is this set, not
    /// `nextEvents`: a person's own composed occurrence is the schedule, not
    /// a booking against it, so a cadence person's overdue nag is never
    /// softened by their series.
    @State private var booked: Set<Int64> = []
    /// Each queued person's `colorSeed`, for the avatar. The queue's wire
    /// entry carries no seed, so the one people read this screen already
    /// makes lends it — no wire change for a colour.
    @State private var seeds: [Int64: Int64] = [:]
    /// The record sheet Catch Up presents, keyed by person like the detail's.
    @State private var catchUpTarget: RecordTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Held while this screen is the one showing — the queue's ⌘R, and the
    /// reason the shell's "not wired yet" floor never answers it instead.
    @State private var claim: TomClaim?
    @FocusState private var focusedStop: DueStop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick
    /// answers — lives in `FocusWalkModifier`, whose park reads the queue
    /// after this screen's `onAppear` reload has filled it.
    @State private var walkedStop: DueStop?
    /// The walk claim this screen took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this screen owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself. The same gate
    /// the tick handlers run; the report yields while a sheet or another
    /// window's screen owns the pointer.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The screen's focus vocabulary and the walk's stops, together: the
    /// feed-problem card when it is shown, the undo card while an undo copy
    /// exists beside the database, and the queue's rows. Both cards are
    /// production — their carets and their taps are real behavior; only the
    /// walk that counts these stops is debug.
    private enum DueStop: Hashable {
        case problemCard
        case undoCard
        case row(Int64)
        case catchUp(Int64)
        case dismissDue(Int64)
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // The card sits above the heading and stays up, quietly, until
                // a later attempt succeeds — a feed that could not be fetched
                // is not an error to dismiss.
                if !model.refresher.problems.isEmpty {
                    problemCard
                }
                // The undo card above the heading too, gated on the same
                // stat the menu greys from — drawn while the copy beside the
                // database exists, and dropped the moment that stops being
                // true.
                if model.undoBackupPath != nil {
                    undoCard
                }
                Text(entries.isEmpty ? "Due for a 1:1" : "Due for a 1:1 (\(entries.count))")
                    .pageTitle()
                    .accessibilityIdentifier(TomIdentifiers.due)
                if entries.isEmpty {
                    EmptyState(systemImage: "checkmark.seal", words: "Nobody is due. 🎉")
                }
                // The queue as one grouped card, rows divided by inset
                // rules — the grouped-list look, kept as plain views because
                // the first row's real keyboard focus at launch is what the
                // flow tests press through (see the type's doc).
                if !entries.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.personId) { index, entry in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 56)
                            }
                            row(entry)
                        }
                    }
                    .padding(.vertical, 4)
                    .background(.background.secondary, in: tomCardShape)
                    .overlay(tomCardShape.strokeBorder(.separator.opacity(0.5)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            // People entering and leaving the queue (a settled feed pass, a
            // recorded 1:1, an archive) move rather than jump — unless the
            // user asked for reduced motion.
            .animation(reduceMotion ? nil : .smooth, value: entries.map(\.personId))
            .animation(reduceMotion ? nil : .smooth, value: model.refresher.problems.isEmpty)
            .animation(reduceMotion ? nil : .smooth, value: model.undoBackupPath)
        }
        #if DEBUG
        // The person form's and the restore confirmation's sheets stack
        // above this screen (the shell hosts both), so the report yields
        // while either is open — SearchView's gate, and only one visible
        // report at a time. Over the page rather than in it, so it takes no
        // line of the layout.
        .overlay(alignment: .topLeading) {
            if !model.personFormPresented, model.restorePrompt == nil, catchUpTarget == nil, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .navigationTitle("Due")
        .onAppear {
            // Claimed before the first read: ⌘R has to work the instant the
            // window opens.
            claim = model.router.claim([
                .refreshFeeds: { await model.refreshFeedsFromHome() }
            ])
            reload()
            focusedStop = firstStop()
        }
        .onDisappear {
            // First, and unconditionally — the router must not be left
            // holding handlers bound to a view that has gone.
            claim?.release()
            claim = nil
        }
        // A pass writes events, and events decide who counts as already
        // scheduled — the queue is re-read only once the pass is over (the
        // settling rule: per-feed spinners toggling would re-read the whole
        // queue to change nothing on screen).
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
        }
        // The other screen's writes move this queue too — archiving someone
        // due takes them out of it — and the revision counter is the only
        // signal the two split halves share.
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        .sheet(item: $catchUpTarget) { target in
            RecordView(target: target, model: model)
        }
        #if DEBUG
        // The walk parks where the caret parked — the problem card when
        // one is shown, else the queue's own first row, or nowhere
        // honestly when there is neither — through `FocusWalkModifier`,
        // whose park runs after this `onAppear`'s reload, as the old
        // in-`onAppear` park did.
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// One person owed a 1:1, drilled into through every channel a user has
    /// — Return at the focused stop, a mouse tap, and VoiceOver activation —
    /// because the release build shipped only Return and a real click found
    /// nothing. The two halves live on deliberately different nodes, which is
    /// the only shape in which they cannot collide: an identified button
    /// element folds every text inside or beneath it into one merged label
    /// (witnessed twice over — Button-over-the-row vended its activation and
    /// hid all four of the rows' readable sentences, and the row's own
    /// container typed and identified the same way folded them identically),
    /// while the flow tests and `pressFocused` both need the identifier and
    /// the keyboard focus on one node. So the visible row is plain — no
    /// accessibility modifiers at all, every name/subtitle/severity text
    /// stays individually exposed, its gesture stays the pointer channel
    /// SearchView's hit row has always been — and the drill-in's button is a
    /// colorless one *behind* the row, holding the identifier, the focus
    /// stop, Return, and the activation a screen-reader double-tap reaches.
    /// The Catch Up and Dismiss buttons are ordinary siblings to the right
    /// of the severity, so they stay separate AX elements. Undo's card is
    /// the same node shape (Button + identifier + focus) the suite has
    /// pressed through for hundreds of runs.
    @ViewBuilder
    private func row(_ entry: DueEntry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            PersonAvatar(name: entry.name, colorSeed: seeds[entry.personId] ?? entry.personId)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .fontWeight(.medium)
                Text(subtitle(entry))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing(entry)
            Button {
                catchUp(entry)
            } label: {
                Label("Catch Up", systemImage: "calendar.badge.plus")
            }
            .buttonStyle(.bordered)
            .help("Catch Up")
            .accessibilityIdentifier(TomIdentifiers.catchUp(personId: entry.personId))
            .focused($focusedStop, equals: .catchUp(entry.personId))
            .onKeyPress(.return) {
                catchUp(entry)
                return .handled
            }
            Button {
                dismissDue(entry)
            } label: {
                Text("Dismiss")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityIdentifier(TomIdentifiers.dismissDue(personId: entry.personId))
            .focused($focusedStop, equals: .dismissDue(entry.personId))
            .onKeyPress(.return) {
                dismissDue(entry)
                return .handled
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            model.showPerson(id: entry.personId)
        }
        .background {
            Button {
                model.showPerson(id: entry.personId)
            } label: {
                Color.clear
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($focusedStop, equals: .row(entry.personId))
            .onKeyPress(.return) {
                model.showPerson(id: entry.personId)
                return .handled
            }
            .accessibilityIdentifier(TomIdentifiers.due(personId: entry.personId))
        }
    }

    /// Catch Up opens the same record sheet the person detail presents,
    /// keyed by the entry's person; saving writes through
    /// `AppModel.recordMeeting` and the revision bump reloads this queue.
    private func catchUp(_ entry: DueEntry) {
        catchUpTarget = RecordTarget(id: entry.personId, personName: entry.name)
    }

    /// Dismiss skips the due slot this entry names — `entry.dueOn`, not
    /// today — so the person leaves the queue until the next unsettled
    /// slot. A failure publishes the bridge's sentence and reloads nothing.
    private func dismissDue(_ entry: DueEntry) {
        do {
            try model.dismissDue(personId: entry.personId, dueOn: entry.dueOn)
            reload()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// The subtitle word for word: the never-met branch, the last-met
    /// branch, and the booked event appended when a feed has one.
    /// `CalendarDay`'s own description is the `YYYY-MM-DD` display form;
    /// the event's instant is a date, so `ymd` reads its local components,
    /// as it has always displayed them.
    private func subtitle(_ entry: DueEntry) -> String {
        let base = entry.lastMet == nil
            ? "Never met · due \(entry.dueOn)"
            : "Last met \(entry.lastMet!) · due \(entry.dueOn)"
        guard let event = nextEvents[entry.personId] else { return base }
        return "\(base) · \(event.summary) \(ymd(event.startAt))"
    }

    /// The trailing severity: booked beats overdue beats due today, in that
    /// order, with the color of the answer. "Booked" is a stored event row —
    /// the person's own series is the schedule, not a booking.
    @ViewBuilder
    private func trailing(_ entry: DueEntry) -> some View {
        if booked.contains(entry.personId) {
            // The calm end of the ramp: booked, not wrong.
            StatusLabel(status: .scheduled)
        } else if overdueDays(from: entry.dueOn) > 0 {
            StatusLabel(status: .overdue(days: overdueDays(from: entry.dueOn)))
        } else {
            StatusLabel(status: .dueToday)
        }
    }

    /// Whole days from the due day to UTC today, in the same fixed UTC
    /// calendar the day values themselves are kept in (a `CalendarDay` is
    /// the UTC midnight instant minus a time).
    private func overdueDays(from dueOn: CalendarDay) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let due = calendar.date(
            from: DateComponents(year: dueOn.year, month: dueOn.month, day: dueOn.day)
        )!
        let today = utcToday()
        let now = calendar.date(
            from: DateComponents(year: today.year, month: today.month, day: today.day)
        )!
        return calendar.dateComponents([.day], from: due, to: now).day!
    }

    /// The stops the screen offers, in focus order: the feed-problem card
    /// while problems are shown, the undo card while a copy exists — each
    /// card before the queue, the body's order top to bottom — then the
    /// queue's rows. Shared by the appear caret and (debug) the walk, so
    /// both name the same first stop — and rebuilt on every access, because
    /// a settled feed pass moves people in and out (and the card itself in
    /// and out) from underneath a walk that had counted the old set. An
    /// empty queue with no problems and no undo copy is walked honestly as
    /// nothing: there is no next of none, and the report says so rather
    /// than a modulo answering a crash.
    private var walkStops: [DueStop] {
        var stops: [DueStop] = []
        if !model.refresher.problems.isEmpty {
            stops.append(.problemCard)
        }
        if model.undoBackupPath != nil {
            stops.append(.undoCard)
        }
        for entry in entries {
            stops.append(.row(entry.personId))
            stops.append(.catchUp(entry.personId))
            stops.append(.dismissDue(entry.personId))
        }
        return stops
    }

    private func firstStop() -> DueStop? {
        walkStops.first
    }

    /// The home-screen problem card verbatim: one-feed headline, its
    /// "tap to try again" subtitle; plural headline naming the count and
    /// every label, subtitle one `label: message` line each. Red stays red —
    /// a feed that could not be fetched tints the queue itself, not a banner
    /// that times out. The tap opens the Settings window at the Feeds tab,
    /// choosing no row — the card deep-links to the schedule, it does not
    /// fetch anything itself. A
    /// Button folds its nested Text into one AX element on macOS — the two
    /// sentences live nowhere below it — so the label is named explicitly:
    /// a screen reader reads both lines as spoken, and the flow tests read
    /// the card's own label rather than hunting child text that never
    /// exists.
    @ViewBuilder
    private var problemCard: some View {
        Button {
            model.openFeedsSettings()
        } label: {
            NoticeCard(
                systemImage: "exclamationmark.triangle.fill",
                title: cardHeadline,
                detail: cardSubtitle,
                tone: .problem
            )
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityIdentifier(TomIdentifiers.feedProblem)
        .accessibilityLabel(Text(cardHeadline) + Text(", ") + Text(cardSubtitle))
        .focusable()
        .focused($focusedStop, equals: .problemCard)
        .onKeyPress(.return) {
            model.openFeedsSettings()
            return .handled
        }
    }

    private var cardHeadline: String {
        let problems = model.refresher.problems
        if problems.count == 1, let problem = problems.first {
            return "\(problem.label) did not refresh: \(problem.message)"
        }
        return "\(problems.count) feeds did not refresh · "
            + problems.map(\.label).joined(separator: ", ")
    }

    private var cardSubtitle: String {
        let problems = model.refresher.problems
        if problems.count == 1 {
            return "The events behind this list are the last ones fetched. Tap to try again."
        }
        return problems.map { "\($0.label): \($0.message)" }.joined(separator: "\n")
    }

    /// The home-screen undo card: the whole card is the button, and its press
    /// opens the same confirmation the menu's keyless "Undo Last Restore"
    /// reaches — one flow, two doors, the export toolbar's ruling carried
    /// here. It is an offer, not a problem, so it borrows the problem card's
    /// shape and a neutral fill — explicitly not its red. Like that card it is a
    /// Button, which folds its nested Text into one AX element — the path
    /// lives nowhere below it — so the label names both spoken lines
    /// explicitly, and the flow tests read the card by its identifier and
    /// the path inside its label.
    @ViewBuilder
    private var undoCard: some View {
        Button {
            TomRootView.runUndoRestore(model: model)
        } label: {
            NoticeCard(
                systemImage: "arrow.uturn.backward.circle.fill",
                title: "Undo the last restore",
                detail: model.undoBackupPath ?? ""
            )
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityIdentifier(TomIdentifiers.undoRestore)
        .accessibilityLabel(Text("Undo the last restore, ") + Text(model.undoBackupPath ?? ""))
        .focusable()
        .focused($focusedStop, equals: .undoCard)
        .onKeyPress(.return) {
            TomRootView.runUndoRestore(model: model)
            return .handled
        }
    }

    #if DEBUG
    /// The stop's real action: the card's deep link to the feeds tab, a
    /// row's Return handler — each re-checked against what is on screen now,
    /// so a walk racing a heal (the card vanishing) or a reload (the person
    /// leaving the queue) finds nothing and does nothing (FeedsView's
    /// precedent). Activation calls the action directly, so the guard is the
    /// only thing standing between a stale walked stop and a real navigation.
    private func activate(_ stop: DueStop) {
        switch stop {
        case .problemCard:
            guard !model.refresher.problems.isEmpty else { return }
            model.openFeedsSettings()
        case .undoCard:
            guard model.undoBackupPath != nil else { return }
            TomRootView.runUndoRestore(model: model)
        case .row(let id):
            guard entries.contains(where: { $0.personId == id }) else { return }
            model.showPerson(id: id)
        case .catchUp(let id):
            guard let entry = entries.first(where: { $0.personId == id }) else { return }
            catchUp(entry)
        case .dismissDue(let id):
            guard let entry = entries.first(where: { $0.personId == id }) else { return }
            dismissDue(entry)
        }
    }

    /// The report name for a stop — the same strings the identifiers carry,
    /// which is what the tests' focus walk polls for.
    private func stopIdentifier(_ stop: DueStop) -> String {
        switch stop {
        case .problemCard: TomIdentifiers.feedProblem
        case .undoCard: TomIdentifiers.undoRestore
        case .row(let id): TomIdentifiers.due(personId: id)
        case .catchUp(let id): TomIdentifiers.catchUp(personId: id)
        case .dismissDue(let id): TomIdentifiers.dismissDue(personId: id)
        }
    }
    #endif

    /// Reload — the queue, its booked events, and the same stat that greys
    /// "Undo Last Restore" riding along, so the menu stays honest about a
    /// copy deleted by hand and the undo card is drawn or dropped from that
    /// very read (people and archived ride with `PeopleView`, the sections
    /// this screen used to carry).
    private func reload() {
        do {
            let due = try model.service.dueReport(today: utcToday())
            var events: [Int64: CalendarEvent] = [:]
            var booked: Set<Int64> = []
            for entry in due {
                if let event = try model.service.nextEventForPerson(personId: entry.personId) {
                    events[entry.personId] = event
                }
                if try model.service.nextBookedEventForPerson(personId: entry.personId) != nil {
                    booked.insert(entry.personId)
                }
            }
            var seedMap: [Int64: Int64] = [:]
            for person in try model.service.listPeople(includeArchived: false) {
                seedMap[person.id] = person.colorSeed
            }
            entries = due
            nextEvents = events
            self.booked = booked
            seeds = seedMap
            model.refreshUndoAvailability()
        } catch {
            // The one sentence the bridge wrote goes where the user reads
            // sentences — this read carries the whole screen, so the screen
            // showing no queue is a problem, not a report.
            model.publishProblem("\(error)")
        }
    }
}
