import SwiftUI
import TomKit

/// The due queue — the old app's home screen, whose body the old home screen drew as
/// a counted heading, an empty sentence, and one card per `DueEntry`: name,
/// a subtitle of last-met/due (plus the booked event once a feed has their
/// next 1:1), and a trailing severity. The sentences are the old app's verbatim;
/// the colors are its red/orange/blue-grey severity ramp, which reads here
/// as ordinary label tints rather than per-style overrides.
///
/// The two decisions the old app's route made for this screen travel differently
/// here. Opening a person was a pushed route; the native shell has no route,
/// so firing a row calls `AppModel.showPerson` — select People and carry the
/// person id (`selectedPersonId`, which Task 10's PeopleView reads). And the
/// ⌘R that the old app's `_refreshFeeds` answered is claimed for exactly as long as
/// this screen is up — the router's last-claim-wins rule hands the command
/// back to the shell's floor when the screen goes away, exactly as the old app's
/// `initState`/`dispose` claim/release pair did.
///
/// Focus is the queue's own: the first row takes keyboard focus on appear,
/// and Return fires the focused row. That is a deliberate contract with the
/// flow tests — no synthesized click reaches this app's window contents on
/// this machine (`TomAppSession` records the runs), so a row is pressed by
/// typing at it, and a list you can walk with arrows and press with Return
/// is what a keyboard-first macOS queue would offer a user anyway. The
/// debug walk joins the queue's own focus with the app-wide one (SearchView's
/// protocol): the stops are the feed-problem card while it is shown — above
/// the heading, first in focus order, exactly where the old app's card sat — the
/// undo card while a copy exists beside the database, then
/// the queue's rows, rebuilt each hop because a settled feed pass moves
/// people in and out from underneath a walk that had counted the old set,
/// and a stop's activation is that stop's real action: the card's deep link
/// to the feeds screen, a row's Return handler.
@MainActor
public struct DueView: View {
    private let model: AppModel

    @State private var entries: [DueEntry] = []
    @State private var nextEvents: [Int64: CalendarEvent] = [:]
    /// Held while this screen is the one showing — the queue's ⌘R, and the
    /// reason the shell's "not wired yet" floor never answers it instead.
    @State private var claim: TomClaim?
    @FocusState private var focusedStop: DueStop?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: DueStop?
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
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // The old app's card sat above the heading and stayed up, quietly,
                // until a later attempt succeeded — a feed that could not be
                // fetched is not an error to dismiss.
                if !model.refresher.problems.isEmpty {
                    problemCard
                }
                // The undo card above the heading too, gated on the same
                // stat the menu greys from — the old app drew it on the home screen
                // while the copy beside the database existed, and dropped it
                // the moment that stopped being true.
                if model.undoBackupPath != nil {
                    undoCard
                }
                Text(entries.isEmpty ? "Due for a 1:1" : "Due for a 1:1 (\(entries.count))")
                    .font(.title2.weight(.semibold))
                    .accessibilityIdentifier(TomIdentifiers.due)
                if entries.isEmpty {
                    Text("Nobody is due. 🎉")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries, id: \.personId) { entry in
                    row(entry)
                }
                #if DEBUG
                // The person form's and the restore confirmation's sheets
                // stack above this screen (the shell hosts both), so the
                // report yields while either is open — SearchView's gate,
                // and only one visible report at a time.
                if !model.personFormPresented, model.restorePrompt == nil {
                    Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            // Claimed before the first read, as the old app claimed before reading:
            // ⌘R has to work the instant the window opens.
            claim = model.router.claim([
                .refreshFeeds: { await model.refreshFeedsFromHome() }
            ])
            reload()
            focusedStop = firstStop()
            #if DEBUG
            // The walk parks where the caret parked — the problem card when
            // one is shown, else the queue's own first row, or nowhere
            // honestly when there is neither.
            walkedStop = firstStop()
            focusToken = model.claimTestFocus()
            #endif
        }
        .onDisappear {
            // First, and unconditionally — the router must not be left
            // holding handlers bound to a view that has gone.
            claim?.release()
            claim = nil
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
        }
        // A pass writes events, and events decide who counts as already
        // scheduled — the queue is re-read only once the pass is over, which
        // is the old app's `_feedsSettled` rule (per-feed spinners toggling would
        // re-read the whole queue to change nothing on screen).
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
        }
        // The other screen's writes move this queue too — archiving someone
        // due takes them out of it — and the revision counter is the only
        // signal the two split halves share.
        .onChange(of: model.dataRevision) { _, _ in
            reload()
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
    /// Undo's card is the same node shape (Button + identifier + focus) the
    /// suite has pressed through for hundreds of runs.
    @ViewBuilder
    private func row(_ entry: DueEntry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(subtitle(entry))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing(entry)
        }
        .padding(.vertical, 4)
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

    /// The old app's `_dueSubtitle` word for word: the never-met branch, the
    /// last-met branch, and the booked event appended when a feed has one.
    /// `CalendarDay`'s own description is the `YYYY-MM-DD` display form;
    /// the event's instant is a date, so `ymd` reads its local components as
    /// The old app's local `DateTime` did.
    private func subtitle(_ entry: DueEntry) -> String {
        let base = entry.lastMet == nil
            ? "Never met · due \(entry.dueOn)"
            : "Last met \(entry.lastMet!) · due \(entry.dueOn)"
        guard let event = nextEvents[entry.personId] else { return base }
        return "\(base) · \(event.summary) \(ymd(event.startAt))"
    }

    /// The old app's `_dueTrailing`: booked beats overdue beats due today, in that
    /// order, with the color of the answer.
    @ViewBuilder
    private func trailing(_ entry: DueEntry) -> some View {
        if nextEvents[entry.personId] != nil {
            // The old app's blueGrey — the calm end of the ramp: booked, not wrong.
            Text("scheduled")
                .foregroundStyle(.secondary)
        } else if overdueDays(from: entry.dueOn) > 0 {
            Text("\(overdueDays(from: entry.dueOn))d overdue")
                .foregroundStyle(.red)
        } else {
            Text("due today")
                .foregroundStyle(.orange)
        }
    }

    /// Whole days from the due day to UTC today — the old app's
    /// `todayUtc().difference(dueOn).inDays`, in the same fixed UTC calendar
    /// the day values themselves are kept in (the old app's dates traveled as UTC
    /// midnight microseconds; a `CalendarDay` is that instant minus a time).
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
    /// both name the same first stop.
    private var walkStops: [DueStop] {
        var stops: [DueStop] = []
        if !model.refresher.problems.isEmpty {
            stops.append(.problemCard)
        }
        if model.undoBackupPath != nil {
            stops.append(.undoCard)
        }
        stops.append(contentsOf: entries.map { DueStop.row($0.personId) })
        return stops
    }

    private func firstStop() -> DueStop? {
        walkStops.first
    }

    /// The old app's home-screen problem card (the old home screen's `_feedProblems`)
    /// verbatim: one-feed headline, its "tap to try again" subtitle; plural
    /// headline naming the count and every label, subtitle one `label:
    /// message` line each. Red stays red — a feed that could not be fetched
    /// tints the queue itself, not a banner that times out. The tap is the old app's
    /// `_openFeeds`: select the feeds screen, choosing no row — the card
    /// deep-links to the schedule, it does not fetch anything itself. A
    /// Button folds its nested Text into one AX element on macOS — the two
    /// sentences live nowhere below it — so the label is named explicitly:
    /// a screen reader reads both lines as spoken, and the flow tests read
    /// the card's own label rather than hunting child text that never
    /// exists.
    @ViewBuilder
    private var problemCard: some View {
        Button {
            model.selection = .feeds
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title3)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cardHeadline)
                    Text(cardSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(TomIdentifiers.feedProblem)
        .accessibilityLabel(Text(cardHeadline) + Text(", ") + Text(cardSubtitle))
        .focusable()
        .focused($focusedStop, equals: .problemCard)
        .onKeyPress(.return) {
            model.selection = .feeds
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

    /// The old app's home-screen undo card: the whole card is the button, and its
    /// press opens the same confirmation the menu's keyless "Undo Last
    /// Restore" reaches — one flow, two doors, the export toolbar's ruling
    /// carried here. The old app drew it as a default Card, which is a *neutral*
    /// fill: this is an offer, not a problem, so it borrows the problem
    /// card's shape and explicitly not its red. Like that card it is a
    /// Button, which folds its nested Text into one AX element — the path
    /// lives nowhere below it — so the label names both spoken lines
    /// explicitly, and the flow tests read the card by its identifier and
    /// the path inside its label.
    @ViewBuilder
    private var undoCard: some View {
        Button {
            TomRootView.runUndoRestore(model: model)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Undo the last restore")
                    Text(model.undoBackupPath ?? "")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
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
    /// The stops the walk visits: the problem card while it is shown, the
    /// undo card while a copy exists, then the queue's rows in body order —
    /// rebuilt each hop, because a settled
    /// feed pass moves people in and out (and the card itself in and out)
    /// from underneath a walk that had counted the old set. An empty queue
    /// with no problems is walked honestly as nothing: there is no next of
    /// none, and the report says so rather than a modulo answering a crash.
    private func advanceWalk() {
        let stops = walkStops
        guard !stops.isEmpty else {
            walkedStop = nil
            return
        }
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    /// The stop's real action: the card's deep link to the feeds screen, a
    /// row's Return handler — each re-checked against what is on screen now,
    /// so a walk racing a heal (the card vanishing) or a reload (the person
    /// leaving the queue) finds nothing and does nothing (FeedsView's
    /// precedent). Activation calls the action directly, so the guard is the
    /// only thing standing between a stale walked stop and a real navigation.
    private func activateWalked() {
        switch walkedStop {
        case .problemCard:
            guard !model.refresher.problems.isEmpty else { return }
            model.selection = .feeds
        case .undoCard:
            guard model.undoBackupPath != nil else { return }
            TomRootView.runUndoRestore(model: model)
        case .row(let id):
            guard entries.contains(where: { $0.personId == id }) else { return }
            model.showPerson(id: id)
        case nil: break
        }
    }

    /// The report name for a stop — the same strings the identifiers carry,
    /// which is what the tests' focus walk polls for.
    private func stopIdentifier(_ stop: DueStop) -> String {
        switch stop {
        case .problemCard: TomIdentifiers.feedProblem
        case .undoCard: TomIdentifiers.undoRestore
        case .row(let id): TomIdentifiers.due(personId: id)
        }
    }
    #endif

    /// The old app's `_refresh` minus the home screen's other sections (people and
    /// archived ride with PeopleView, Task 10) — the queue, its booked
    /// events, and the same stat that greys "Undo Last Restore" riding
    /// along, so the menu stays honest about a copy deleted by hand and the
    /// undo card is drawn or dropped from that very read.
    private func reload() {
        do {
            let due = try model.service.dueReport(today: utcToday())
            var events: [Int64: CalendarEvent] = [:]
            for entry in due {
                if let event = try model.service.nextEventForPerson(personId: entry.personId) {
                    events[entry.personId] = event
                }
            }
            entries = due
            nextEvents = events
            model.refreshUndoAvailability()
        } catch {
            // The old app let the read throw into the framework; here the one
            // sentence the bridge wrote goes where the user reads
            // sentences — and home's loaders were `showError` sites, so
            // the screen showing no queue is a problem, not a report.
            model.publishProblem("\(error)")
        }
    }
}
