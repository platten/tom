import SwiftUI
import TomKit

/// The calendar screen: the month a person reads, as whole Sunday-to-Saturday
/// week-cells of the 1:1s TOM stores. The header names the month and year and
/// holds its two walk stops — prev and next, whose real actions shift the
/// grid one calendar month each way (month arithmetic, never a date offset).
/// Days from the neighbouring months keep their real numbers in secondary
/// grey, and today's number wears a ring in the accent.
///
/// The grid is `MonthGrid`'s arithmetic — days-in-month and the first day's
/// weekday come from Foundation's `Calendar`, so leap years are Foundation's
/// job — and the screen reads exactly the grid's half-open window through
/// `eventsBetween`, the pair `MonthGrid` hands over verbatim. Day's events
/// draw as chips — a person's initial on their `personTint`, in start-time
/// order, three to a cell with a `+n` chip for the rest; an event with no
/// person (the attendee matched nobody, or the person was archived away) is a
/// secondary-grey chip with the summary's first letter, never a missing one.
/// Clicking a chip opens its details popover — summary, person, local time
/// range, and an Edit… door onto the edit sheet; an unassigned event's
/// popover carries the fix itself, an Assign-person popup that edits through
/// to the core the moment someone is chosen. Clicking a whole cell opens the
/// create sheet prefilled for that day; both sheets reload the grid on a save
/// and make no service call at all on a cancel. Popovers and sheets refuse to
/// coexist, so the Edit… door closes its popover as it presents. This
/// machine's UI tests reach both doors through the walk, not the mouse.
///
/// Identifier placement follows the container-promotion ruling: the id rides
/// each cell's container, so a cell reads as one AX element whose value
/// carries its corner number, while the header's title and buttons — and each
/// event chip, drawn as a sibling *outside* the promoted card (`dayCell` says
/// why) — stay individually reachable by their own keys. The screen claims no
/// commands — nothing in
/// `TomCommand` leads here the way ⌘⇧F leads to Feeds — which is People's
/// precedent, not an oversight.
///
/// The debug walk visits prev, then next, then the create door (the walk's
/// stand-in for a cell click, activated on today), then each visible chip's
/// details stop and that event's edit-sheet entry; a test launch may pin *which*
/// month the screen opens on (`TestHooks.calendarMonth` — the wall-clock
/// month is no use as a fixture, it moves), read here in init so the pinned
/// month is the screen's first frame, not a correction after it.
@MainActor
public struct CalendarView: View {
    private let model: AppModel

    /// The visible month, in all its cell arithmetic. Prev/next and the
    /// walk's activations replace it wholesale via `MonthGrid.shifted`.
    @State private var grid: MonthGrid
    /// The window's events, in the effective-time order the wire answers in.
    @State private var events: [CalendarEvent] = []
    /// The events bucketed by local day — one pass over the window when it
    /// changes, so a render reads each cell's chips and hidden count from a
    /// dictionary hit instead of rescanning the whole window per cell. Keyed
    /// by `grid.calendar.startOfDay`, the same day rule `isDate(_:inSameDayAs:)`
    /// compares; per-day order is the wire's effective-time order, which the
    /// filter it replaces preserved.
    @State private var eventsByDay: [Date: [CalendarEvent]] = [:]
    /// The active people — chips tint and name from this map, and the
    /// popover's assign picker lists exactly it (an archived person is no
    /// pickable answer).
    @State private var people: [Person] = []
    /// The chip whose details popover stands, if any. One at a time is the
    /// point: popovers refuse to coexist, and the walk opens them one stop at
    /// a time exactly as a click does.
    @State private var detailsEvent: CalendarEvent?
    /// The assign picker's pending choice; choosing applies immediately (the
    /// event has a person the moment a name is picked, Review Focus 4), so
    /// this state lives only between the pick and its `onChange`.
    @State private var assignPick: Int64?
    /// The open sheet, if any — one at a time like the popover (the two never
    /// coexist), and the screen's focus report yields to it while it stands:
    /// the sheet carries its own report.
    @State private var sheet: Sheet?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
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

    /// The walk's stops: the header's prev, then next, then the create door,
    /// then per *visible* chip its details stop followed by that event's
    /// edit-sheet entry (a hidden-by-overflow event has nothing to open, and
    /// an event without a drawn chip has no Edit… door either). The header
    /// pair plus the create door is fixed, so the list is never empty (the
    /// modifier's park needs a first stop).
    private enum Stop: Hashable {
        case prev, next, addToday
        case details(eventId: Int64)
        // The popover's doors, by kind: recurring gets the three per-day
        // doors, local gets edit plus cancel, feed gets edit only.
        case edit(eventId: Int64)
        case cancelDay(eventId: Int64)
        case moveEvent(eventId: Int64)
        case editSeries(eventId: Int64)
        case cancelEvent(eventId: Int64)
    }

    /// The screen's two sheets, presented one at a time (`item:` replaces the
    /// selection, exactly as `detailsEvent` does for popovers): a day click
    /// schedules, an Edit… door retimes or reassigns. The id only has to
    /// distinguish presentations — the payload (the tapped day, the live
    /// event row) rides the case itself.
    private enum Sheet: Identifiable {
        case add(day: Date)
        case edit(event: CalendarEvent)
        case move(event: CalendarEvent)
        case series(personId: Int64)

        var id: String {
            switch self {
            case .add(let day): "add-\(day.timeIntervalSince1970)"
            case .edit(let event): "edit-\(event.id)"
            case .move(let event): "move-\(event.id)"
            case .series(let personId): "series-\(personId)"
            }
        }
    }

    public init(model: AppModel) {
        self.model = model
        // The grid's contract calendar: Sunday-first Gregorian in the user's
        // zone, so cells and chip bucketing share one clock (MonthGrid's doc).
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 1
        calendar.timeZone = .autoupdatingCurrent
        let now = calendar.dateComponents([.year, .month], from: Date())
        var opened = MonthGrid(year: now.year!, month: now.month!, calendar: calendar)
        #if DEBUG
        // A launch that names its month gets it as its first frame; a value
        // naming no month is ignored with a log line rather than honoured —
        // `initialSection`'s reason carried to this call site.
        if let raw = TestHooks.calendarMonth {
            if let (year, month) = Self.pinnedMonth(raw) {
                opened = MonthGrid(year: year, month: month, calendar: calendar)
            } else {
                NSLog("TOM ignored an unknown TOM_TEST_CALENDAR_MONTH: \(raw)")
            }
        }
        #endif
        self._grid = State(initialValue: opened)
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
    }

    public var body: some View {
        VStack(spacing: 12) {
            header
            weekdayTitles
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(grid.cells, id: \.date) { cell in
                    dayCell(cell)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        #if DEBUG
        // The report rides over the grid rather than in it. It yields while
        // the shell's person form stacks above this screen, and while one of
        // this screen's own sheets is up — the sheet carries its own report.
        .overlay(alignment: .topLeading) {
            if !model.personFormPresented, sheet == nil, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .navigationTitle("Calendar")
        .onAppear {
            reload()
            // A request raised from another section arrives here: the
            // destination view is fresh, and a change the view was not on
            // screen for is one onChange never saw. Deferred while one of
            // this screen's own sheets is up — the open sheet keeps its
            // draft, and the sheet-close door below delivers the request.
            if sheet == nil, let day = model.consumeAddEventRequest() { sheet = .add(day: day) }
        }
        .onChange(of: model.addEventRequest) {
            // The same door for the case onChange can see: the request raised
            // while the calendar is already up. Consuming clears it, so the
            // second firing (the clear) finds nothing. Deferred while a sheet
            // is up — replacing it would discard its draft.
            guard sheet == nil else { return }
            if let day = model.consumeAddEventRequest() { sheet = .add(day: day) }
        }
        .onChange(of: sheet == nil) { _, noSheet in
            // The deferred request's door: a request raised while a sheet was
            // up waits for this one to close, then stands for itself.
            guard noSheet, let day = model.consumeAddEventRequest() else { return }
            sheet = .add(day: day)
        }
        // The same settling rule the feeds screen runs: an automatic pass
        // changes exactly what this screen shows, and once the pass is over
        // is when the new events have arrived.
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
        }
        // A database-wide swap — a restore or its undo — lands through the
        // revision counter, the same signal the other split screens watch;
        // without this the grid keeps showing the events it read before the
        // restore landed.
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        // The popover's assign picker applies the moment a name is picked —
        // a pick *is* the save, there is no button for it (the create sheet
        // is the door with buttons). One person-only edit, then the reload
        // that tints the chip and turns the popover's picker into a name.
        .onChange(of: assignPick) { _, picked in
            guard let picked, let event = detailsEvent, event.personId != picked else { return }
            do {
                _ = try model.service.editEvent(id: event.id, personId: picked, startAt: nil, endAt: nil)
            } catch {
                model.publishProblem("\(error)")
            }
            assignPick = nil
            reload()
        }
        // The presenter both sheets come through: the save callbacks are the
        // grid's reload, and *only* a save reaches them — a cancel dismisses
        // without calling the service, so nothing reloads because nothing
        // changed. The people list rides along as the sheet opened to see it.
        .sheet(item: $sheet) { presented in
            switch presented {
            case .add(let day):
                AddEventSheet(model: model, day: day, people: people) { reload() }
            case .edit(let event):
                EditEventSheet(model: model, event: event, people: people) { reload() }
            case .move(let event):
                MoveEventSheet(model: model, event: event, people: people) { reload() }
            case .series(let personId):
                // The active list first, the store behind it: an archived
                // person's series still stands, and this door edits it.
                let person = people.first { $0.id == personId }
                    ?? (try? model.service.getPerson(id: personId))
                if let person {
                    SeriesEditSheet(model: model, person: person, people: people) { reload() }
                }
            }
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// The month's name as a person reads it — "August 2026" in English, and
    /// whatever the locale says elsewhere; the words follow the locale, the
    /// month follows `grid`. Built from the 1st of the grid's own month, not
    /// from `rangeStart`, which for a leadingSunday month sits in the month
    /// before.
    private var monthTitle: String {
        let first = grid.calendar.date(from: DateComponents(year: grid.year, month: grid.month, day: 1))!
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.calendar = grid.calendar
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: first)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                shift(months: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .help("Previous month")
            .accessibilityIdentifier(TomIdentifiers.calendarPrev)
            Text(monthTitle)
                .font(.title3.weight(.semibold))
                .accessibilityIdentifier(TomIdentifiers.calendarTitle)
            Button {
                shift(months: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .help("Next month")
            .accessibilityIdentifier(TomIdentifiers.calendarNext)
            Spacer()
        }
    }

    /// Sunday first, exactly as the cells below are — one Foundation array,
    /// never a hand-typed week.
    private var weekdayTitles: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(Array(grid.calendar.shortWeekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// One week-cell: the promoted card underneath, the day's chips as a
    /// sibling column on top. The `calendarDay` id rides the card's container,
    /// which reads the cell as one AX element hiding its children (the
    /// container-promotion ruling) — so the chips must live *outside* that
    /// subtree to stay reachable by their own ids. The ZStack sibling is what
    /// makes both readings work; the flow tests find a chip by its id and
    /// witness containment by frame. A chip draws over the card (ZStack
    /// hit-tests top-down), so tapping one opens details while the rest of
    /// the cell still taps through to schedule.
    @ViewBuilder
    private func dayCell(_ cell: MonthGridCell) -> some View {
        let dayEvents = eventsByDay[grid.calendar.startOfDay(for: cell.date)] ?? []
        let shown = Array(dayEvents.prefix(3))
        ZStack(alignment: .topLeading) {
            dayCard(cell)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(shown, id: \.id) { event in
                    chip(event)
                }
                let hidden = dayEvents.count - shown.count
                if hidden > 0 {
                    Text("+\(hidden)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.25)))
                }
            }
            .padding(.top, 32)  // clears the day number above it
            .padding(.leading, 6)
        }
    }

    /// The cell's card: its number (greyed for an adjacent month, ringed for
    /// today), the recessed adjacency fill, the promoted `calendarDay` id,
    /// and the whole-cell click. `maxHeight` lets it grow to whatever the chip
    /// column beside it needs, so a busy day's card is never shorter than its
    /// own chips.
    @ViewBuilder
    private func dayCard(_ cell: MonthGridCell) -> some View {
        Text("\(cell.dayOfMonth)")
            .foregroundStyle(cell.inMonth ? Color.primary : Color.secondary)
            .frame(width: 22, height: 22)
            .background {
                if grid.calendar.isDate(cell.date, equalTo: Date(), toGranularity: .day) {
                    Circle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                // A greyed adjacent-month cell keeps the card but recesses it;
                // the number above already carries whose month it is.
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.background.secondary.opacity(cell.inMonth ? 0 : 0.5))
                    )
            )
            .accessibilityIdentifier(TomIdentifiers.calendarDay(cell.date))
            .contentShape(Rectangle())
            .onTapGesture { dayTapped(cell.date) }
    }

    /// The chip: the person's initial — the summary's first letter when no
    /// person — white on a capsule of their `personTint`, or secondary grey
    /// when unassigned. Colour never carries identity alone: the popover says
    /// in words what the tint only hints at, so an unassigned event's grey
    /// chip is a chip that admits it needs a name, and an archived person's
    /// event reads the same way rather than as a missing one (Review Focus 4).
    /// The `calendar-event-<id>` key rides this sibling so tests and assistive
    /// tech reach one event, not the whole cell.
    @ViewBuilder
    private func chip(_ event: CalendarEvent) -> some View {
        let assigned = person(for: event)
        Text(String((assigned?.name ?? event.summary).prefix(1)).uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Capsule().fill(assigned.map { personTint($0.colorSeed) } ?? Color.secondary))
            .accessibilityIdentifier(TomIdentifiers.calendarEvent(event.id))
            .contentShape(Capsule())
            .onTapGesture { showDetails(of: event) }
            .popover(isPresented: detailsBinding(for: event)) {
                detailsContent(event)
            }
    }

    /// The details popover: what the event is, who it is with (or the picker
    /// that fixes its missing person — Review Focus 4's answer lives inside
    /// the problem's own door), when it runs in local time — and the doors,
    /// by kind. A recurring occurrence is neither a row nor a day's row: it
    /// cannot be edited (the core refuses) and is not cancelled by deletion —
    /// its doors are the day's: cancel the day, move the occurrence, edit the
    /// series. A local 1:1 is the row itself: edit it, or cancel it. A feed's
    /// row is edited here and canceled in its own calendar, so it gets the
    /// edit door alone.
    @ViewBuilder
    private func detailsContent(_ event: CalendarEvent) -> some View {
        let assigned = person(for: event)
        VStack(alignment: .leading, spacing: 8) {
            // The popover's key rides the summary leaf, deliberately NOT the
            // container: an AX dump of this very popover (Task 7) showed an
            // identifier on a macOS popover's content root overwriting every
            // leaf's own — the assign PopUpButton and the Edit button both
            // reported `calendar-event-details` and `event-assign`/
            // `event-edit` matched nothing app-wide. On the headline leaf the
            // key still names the open popover (it exists exactly while the
            // popover does) and each control keeps the identifier it was given.
            Text(event.summary)
                .font(.headline)
                .accessibilityIdentifier(TomIdentifiers.eventDetails)
            if event.kind == .recurring, let assigned {
                // In words, what the chip's doors act on: the series this
                // day belongs to.
                Text("Repeats \(cadenceWord(assigned.cadence))")
                    .foregroundStyle(.secondary)
            }
            if let assigned {
                Text(assigned.name)
                    .foregroundStyle(.secondary)
            } else if event.kind != .recurring {
                // An occurrence cannot be re-assigned — its person is the
                // series' person — so the picker is the row kinds' door.
                Picker("Assign person…", selection: $assignPick) {
                    Text("Choose…").tag(Optional<Int64>.none)
                    ForEach(people, id: \.id) { candidate in
                        Text(candidate.name).tag(Optional(candidate.id))
                    }
                }
                .accessibilityIdentifier(TomIdentifiers.eventAssign)
            }
            Text(timeRange(of: event))
                .font(.callout)
                .foregroundStyle(.secondary)
            doors(for: event)
        }
        .padding(12)
        .frame(width: 240, alignment: .leading)
    }

    /// The cadence in the one lowercase voice the Repeats line speaks — the
    /// picker's capitalized literals are button words, this is a sentence.
    private func cadenceWord(_ cadence: Cadence) -> String {
        switch cadence {
        case .none: "no cadence"
        case .weekly: "weekly"
        case .biweekly: "biweekly"
        case .monthly: "monthly"
        }
    }

    @ViewBuilder
    private func doors(for event: CalendarEvent) -> some View {
        switch event.kind {
        case .recurring:
            // The occurrence's doors: the day is the unit, and each door
            // acts on the series, never on a stored row.
            Button("Cancel this day") { cancelDay(of: event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventCancelDay)
            Button("Move…") { moveRequested(event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventMove)
            Button("Edit series…") { editSeriesRequested(event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventEditSeries)
        case .local:
            Button("Edit…") { editRequested(event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventEdit)
            Button("Cancel 1:1") { cancelEvent(event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventCancel)
        case .feed:
            Button("Edit…") { editRequested(event) }
                .buttonStyle(.glass)
                .accessibilityIdentifier(TomIdentifiers.eventEdit)
        }
    }

    /// The popover's Cancel this day door: the day is marked, the generation
    /// leaves it out, and the grid reloads with the chip gone — the popover
    /// follows its row out (see `reload`'s popover rule).
    private func cancelDay(of event: CalendarEvent) {
        guard let personId = event.personId else { return }
        do {
            try model.service.skipOccurrence(personId: personId, date: event.localDay)
            reload()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// The popover's Move… door: the popover closes as the sheet presents,
    /// the same coexistence rule as Edit…'s.
    private func moveRequested(_ event: CalendarEvent) {
        detailsEvent = nil
        assignPick = nil
        sheet = .move(event: event)
    }

    /// The popover's Edit series… door, onto the person's whole cadence.
    private func editSeriesRequested(_ event: CalendarEvent) {
        guard let personId = event.personId else { return }
        detailsEvent = nil
        assignPick = nil
        sheet = .series(personId: personId)
    }

    /// The popover's Cancel 1:1 door for a local row: the row goes, the grid
    /// reloads, the popover follows its row out.
    private func cancelEvent(_ event: CalendarEvent) {
        do {
            try model.service.deleteEvent(id: event.id)
            reload()
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// One popover on screen is the invariant, so each chip's presentation is
    /// *derived* from the selection instead of owning its own: opening means
    /// "this chip is chosen", closing means "the open one stood down". A plain
    /// `$detailsEvent` would present every chip at once.
    private func detailsBinding(for event: CalendarEvent) -> Binding<Bool> {
        Binding(
            get: { detailsEvent?.id == event.id },
            set: { presented in
                if presented {
                    showDetails(of: event)
                } else if detailsEvent?.id == event.id {
                    detailsEvent = nil
                }
            }
        )
    }

    private func showDetails(of event: CalendarEvent) {
        detailsEvent = event
        assignPick = nil
    }

    /// The popover's Edit… door: the popover closes as the edit sheet
    /// presents — macOS gives the two no coexistence — and the sheet prefills
    /// from the row itself, so nothing the popover showed is lost on the way.
    private func editRequested(_ event: CalendarEvent) {
        detailsEvent = nil
        assignPick = nil
        sheet = .edit(event: event)
    }

    /// The event's person among the *active* people: nil when unassigned, and
    /// nil just the same when the person was archived away — an archived
    /// person is no longer a current answer, and re-assigning through the
    /// popover's picker is exactly what the grey chip is for. This is the
    /// guard Review Focus 4 asks for: the chip always renders, never a crash
    /// over a person_id that points nowhere current.
    private func person(for event: CalendarEvent) -> Person? {
        guard let personId = event.personId else { return nil }
        return people.first { $0.id == personId }
    }

    /// Local times, because the whole point of a day cell is that it is the
    /// person's day — so its chips speak their hours, in their locale. An
    /// event with no declared end reads as a start time alone.
    private func timeRange(of event: CalendarEvent) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        guard let end = event.endAt else { return formatter.string(from: event.startAt) }
        return "\(formatter.string(from: event.startAt)) – \(formatter.string(from: end))"
    }

    /// The whole-cell click: schedule on this day, the create sheet prefilled
    /// with the tapped cell (the walk's `add-today` stop calls exactly this
    /// with today). A popover open on some other chip closes first — the
    /// sheet presents alone, as everything on this screen does.
    private func dayTapped(_ day: Date) {
        detailsEvent = nil
        assignPick = nil
        sheet = .add(day: day)
    }

    /// The one read: the grid's half-open window, verbatim as `MonthGrid`
    /// hands it over, with the people the chips colour and name themselves by
    /// (the active ones — an archived person is not a chip's answer, see
    /// `person(for:)`). A screen showing nothing is a problem, not an ordinary
    /// sentence — the feeds screen's rule for the same fact.
    private func reload() {
        do {
            let fresh = try model.service.eventsBetween(start: grid.rangeStart, end: grid.rangeEnd)
            events = fresh
            var bucket: [Date: [CalendarEvent]] = [:]
            for event in fresh {
                bucket[grid.calendar.startOfDay(for: event.startAt), default: []].append(event)
            }
            eventsByDay = bucket
            people = try model.service.listPeople(includeArchived: false)
        } catch {
            model.publishProblem("\(error)")
        }
        // An open popover follows the live row, not its snapshot: an assign
        // names the person in the popover exactly as it tints the chip. The
        // row leaving the window — a shift clears the selection first — is the
        // popover closing.
        if let open = detailsEvent {
            detailsEvent = events.first { $0.id == open.id }
        }
    }

    /// The month walk both the buttons and the walk's activations run — one
    /// helper so the two doors can never disagree about what "next" means.
    private func shift(months: Int) {
        // The chip that anchored an open popover may not exist in the new
        // month; closing first is the only honest order.
        detailsEvent = nil
        assignPick = nil
        grid = grid.shifted(months: months)
        reload()
    }

    #if DEBUG
    /// `yyyy-MM` or nothing: a bare two-field split, so no locale decides
    /// what a pinned month looks like.
    private static func pinnedMonth(_ raw: String) -> (year: Int, month: Int)? {
        let parts = raw.split(separator: "-", maxSplits: 1)
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month)
        else { return nil }
        return (year, month)
    }

    /// The stops the walk visits: prev, next and the create door — fixed, so
    /// never empty — then each visible chip's details stop followed by that
    /// event's doors, in kind order: recurring gets cancel-day, move and
    /// edit-series; local gets edit and cancel; feed gets edit alone. The
    /// chips are exactly the ones drawn (three to a cell at most): a walk
    /// stop must name what a person can actually click. The doors really live
    /// behind an open popover, but their stops act directly — a stop names
    /// the door, not the number of clicks to reach it.
    private var walkStops: [Stop] {
        [.prev, .next, .addToday]
            + visibleEvents.flatMap { event -> [Stop] in
                switch event.kind {
                case .recurring:
                    [
                        .details(eventId: event.id),
                        .cancelDay(eventId: event.id),
                        .moveEvent(eventId: event.id),
                        .editSeries(eventId: event.id),
                    ]
                case .local:
                    [
                        .details(eventId: event.id),
                        .edit(eventId: event.id),
                        .cancelEvent(eventId: event.id),
                    ]
                case .feed:
                    [.details(eventId: event.id), .edit(eventId: event.id)]
                }
            }
    }

    /// The chips with room on screen: per local day, the first three in
    /// window order — the same slice `shownEvents` draws, computed over the
    /// whole window so one pass enumerates every cell's visible chips.
    private var visibleEvents: [CalendarEvent] {
        var shownPerDay: [Date: Int] = [:]
        var visible: [CalendarEvent] = []
        for event in events {
            let day = grid.calendar.startOfDay(for: event.startAt)
            guard (shownPerDay[day] ?? 0) < 3 else { continue }
            shownPerDay[day, default: 0] += 1
            visible.append(event)
        }
        return visible
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .prev: TomIdentifiers.calendarPrev
        case .next: TomIdentifiers.calendarNext
        case .addToday: TomIdentifiers.addToday
        case .details(let eventId): TomIdentifiers.calendarEvent(eventId)
        case .edit(let eventId): TomIdentifiers.eventEditEntry(eventId)
        case .cancelDay(let eventId): TomIdentifiers.eventCancelDayEntry(eventId)
        case .moveEvent(let eventId): TomIdentifiers.eventMoveEntry(eventId)
        case .editSeries(let eventId): TomIdentifiers.eventEditSeriesEntry(eventId)
        case .cancelEvent(let eventId): TomIdentifiers.eventCancelEntry(eventId)
        }
    }

    /// The stop's real action, which is the control's own: the header buttons
    /// shift one month, `add-today` runs the whole-cell click on today, a
    /// chip's stop opens its details popover, and an edit entry presses that
    /// event's Edit… button — the same calls a click makes. No stale-state
    /// reading is possible here: the shifts act on whatever month is up, and
    /// both event stops re-find their event in the current window rather than
    /// trusting an old snapshot.
    private func activate(_ stop: Stop) {
        switch stop {
        case .prev: shift(months: -1)
        case .next: shift(months: 1)
        case .addToday: dayTapped(grid.calendar.startOfDay(for: Date()))
        case .details(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { showDetails(of: event) }
        case .edit(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { editRequested(event) }
        case .cancelDay(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { cancelDay(of: event) }
        case .moveEvent(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { moveRequested(event) }
        case .editSeries(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { editSeriesRequested(event) }
        case .cancelEvent(let eventId):
            if let event = events.first(where: { $0.id == eventId }) { cancelEvent(event) }
        }
    }
    #endif
}
