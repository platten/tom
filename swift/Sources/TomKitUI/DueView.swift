import SwiftUI
import TomKit

/// The due queue — Dart's home screen, whose body `home_screen.dart` drew as
/// a counted heading, an empty sentence, and one card per `DueEntry`: name,
/// a subtitle of last-met/due (plus the booked event once a feed has their
/// next 1:1), and a trailing severity. The sentences are Dart's verbatim;
/// the colors are its red/orange/blue-grey severity ramp, which reads here
/// as ordinary label tints rather than per-style overrides.
///
/// The two decisions Dart's route made for this screen travel differently
/// here. Opening a person was a pushed route; the native shell has no route,
/// so firing a row calls `AppModel.showPerson` — select People and carry the
/// person id (`selectedPersonId`, which Task 10's PeopleView reads). And the
/// ⌘R that Dart's `_refreshFeeds` answered is claimed for exactly as long as
/// this screen is up — the router's last-claim-wins rule hands the command
/// back to the shell's floor when the screen goes away, exactly as Dart's
/// `initState`/`dispose` claim/release pair did.
///
/// Focus is the queue's own: the first row takes keyboard focus on appear,
/// and Return fires the focused row. That is a deliberate contract with the
/// flow tests — no synthesized click reaches this app's window contents on
/// this machine (`TomAppSession` records the runs), so a row is pressed by
/// typing at it, and a list you can walk with arrows and press with Return
/// is what a keyboard-first macOS queue would offer a user anyway. The
/// debug walk joins the queue's own focus with the app-wide one (SearchView's
/// protocol): the stops are the queue's rows, rebuilt each hop because a
/// settled feed pass moves people in and out from underneath a walk that had
/// counted the old set, and a stop's activation is that row's Return handler.
@MainActor
public struct DueView: View {
    private let model: AppModel

    @State private var entries: [DueEntry] = []
    @State private var nextEvents: [Int64: CalendarEvent] = [:]
    /// Held while this screen is the one showing — the queue's ⌘R, and the
    /// reason the shell's "not wired yet" floor never answers it instead.
    @State private var claim: TomClaim?
    @FocusState private var focusedRow: Int64?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: Int64?
    #endif

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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
                // The person form's sheet stacks above this screen (the shell
                // hosts it), so the report yields while that sheet is open —
                // SearchView's gate, and only one visible report at a time.
                if !model.personFormPresented {
                    Text("FOCUS \(walkedStop.map { TomIdentifiers.due(personId: $0) } ?? "none")")
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            // Claimed before the first read, as Dart claimed before reading:
            // ⌘R has to work the instant the window opens.
            claim = model.router.claim([
                .refreshFeeds: { await model.refreshFeedsFromHome() }
            ])
            reload()
            focusedRow = entries.first?.personId
            #if DEBUG
            // The walk parks where the caret parked — the queue's own first
            // row, or nowhere honestly when the queue is empty.
            walkedStop = entries.first?.personId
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
        // is Dart's `_feedsSettled` rule (per-feed spinners toggling would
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

    /// One person owed a 1:1. Identifier and focus live on the same element:
    /// the flow tests find the row by identifier and press it by typing at
    /// the focused element, and both names must hit the row's node.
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
        .accessibilityIdentifier(TomIdentifiers.due(personId: entry.personId))
        .focusable()
        .focused($focusedRow, equals: entry.personId)
        .onKeyPress(.return) {
            model.showPerson(id: entry.personId)
            return .handled
        }
    }

    /// Dart's `_dueSubtitle` word for word: the never-met branch, the
    /// last-met branch, and the booked event appended when a feed has one.
    /// `CalendarDay`'s own description is the `YYYY-MM-DD` display form;
    /// the event's instant is a date, so `ymd` reads its local components as
    /// Dart's local `DateTime` did.
    private func subtitle(_ entry: DueEntry) -> String {
        let base = entry.lastMet == nil
            ? "Never met · due \(entry.dueOn)"
            : "Last met \(entry.lastMet!) · due \(entry.dueOn)"
        guard let event = nextEvents[entry.personId] else { return base }
        return "\(base) · \(event.summary) \(ymd(event.startAt))"
    }

    /// Dart's `_dueTrailing`: booked beats overdue beats due today, in that
    /// order, with the color of the answer.
    @ViewBuilder
    private func trailing(_ entry: DueEntry) -> some View {
        if nextEvents[entry.personId] != nil {
            // Dart's blueGrey — the calm end of the ramp: booked, not wrong.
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

    /// Whole days from the due day to UTC today — Dart's
    /// `todayUtc().difference(dueOn).inDays`, in the same fixed UTC calendar
    /// the day values themselves are kept in (Dart's dates traveled as UTC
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

    #if DEBUG
    /// The stops the walk visits: the queue's rows in body order — rebuilt
    /// each hop, because a settled feed pass or an archive elsewhere moves
    /// people in and out from underneath a walk that had counted the old set.
    /// An empty queue is walked honestly as nothing: there is no next of none,
    /// and the report says so rather than a modulo answering a crash.
    private func advanceWalk() {
        let stops = entries.map(\.personId)
        guard !stops.isEmpty else {
            walkedStop = nil
            return
        }
        let index = walkedStop.flatMap { id in stops.firstIndex(of: id) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    /// The stop's real action: open the person, the row's own Return handler —
    /// reading the person back out of the rows the screen actually drew, so a
    /// walk racing a reload finds nothing and does nothing rather than opening
    /// someone who left the queue (FeedsView's precedent).
    private func activateWalked() {
        guard let walkedStop,
              entries.contains(where: { $0.personId == walkedStop })
        else { return }
        model.showPerson(id: walkedStop)
    }
    #endif

    /// Dart's `_refresh` minus the home screen's other sections (people and
    /// archived ride with PeopleView, Task 10; the undo card and the feed-
    /// problem card are Tasks 17 and 15) — the queue, its booked events, and
    /// the same stat that greys "Undo Last Restore" riding along so the menu
    /// stays honest about a copy deleted by hand.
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
            // Dart let the read throw into the framework; here the one
            // sentence the bridge wrote goes where the user reads sentences.
            model.publish("\(error)")
        }
    }
}
