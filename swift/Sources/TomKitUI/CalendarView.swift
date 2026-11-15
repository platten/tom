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
/// `eventsBetween`, the pair `MonthGrid` hands over verbatim. Task 7 draws
/// the events as person-coloured chips inside these cells; until then the
/// read still happens (it is the screen's one door to the events), there is
/// simply nothing to draw yet. Clicking a whole cell schedules on that day —
/// Task 8 presents the create sheet from that callback; this machine's UI
/// tests reach it through the walk, not the mouse.
///
/// Identifier placement follows the container-promotion ruling: the id rides
/// each cell's container, so a cell reads as one AX element whose value
/// carries its corner number (and, from Task 7, its chips' words), while the
/// header's title and buttons sit outside any promoted group and stay
/// individually reachable. The screen claims no commands — nothing in
/// `TomCommand` leads here the way ⌘⇧F leads to Feeds — which is People's
/// precedent, not an oversight.
///
/// The debug walk visits prev, then next; a test launch may pin *which*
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
    /// Read from Task 6 on; drawn as chips by Task 7.
    @State private var events: [CalendarEvent] = []
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
    #endif

    /// The walk's stops: the header's prev, then next. Fixed in number, so
    /// the list is never empty (the modifier's park needs a first stop).
    private enum Stop: Hashable {
        case prev, next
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
        // the shell's person form stacks above this screen; the screen's own
        // sheets yield it too once Task 8 gives it any.
        .overlay(alignment: .topLeading) {
            if !model.personFormPresented {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .navigationTitle("Calendar")
        .onAppear { reload() }
        // The same settling rule the feeds screen runs: an automatic pass
        // changes exactly what this screen shows, and once the pass is over
        // is when the new events have arrived.
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
        }
        #if DEBUG
        .focusWalk(model: model, stops: { walkStops }, walked: $walkedStop) { stop in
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

    @ViewBuilder
    private func dayCell(_ cell: MonthGridCell) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(cell.dayOfMonth)")
                .foregroundStyle(cell.inMonth ? Color.primary : Color.secondary)
                .frame(width: 22, height: 22)
                .background {
                    if grid.calendar.isDate(cell.date, equalTo: Date(), toGranularity: .day) {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                    }
                }
            // Task 7 draws the day's chips — person-coloured, in start-time
            // order — in this column under the number.
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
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

    /// The whole-cell click: schedule on this day. Task 8 presents the
    /// create sheet from here, prefilled with the tapped day.
    private func dayTapped(_ day: Date) {
        // Holds no behavior yet on purpose — Task 8's sheet is its only body.
    }

    /// The one read: the grid's half-open window, verbatim as `MonthGrid`
    /// hands it over. A screen showing nothing is a problem, not an ordinary
    /// sentence — the feeds screen's rule for the same fact.
    private func reload() {
        do {
            events = try model.service.eventsBetween(start: grid.rangeStart, end: grid.rangeEnd)
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// The month walk both the buttons and the walk's activations run — one
    /// helper so the two doors can never disagree about what "next" means.
    private func shift(months: Int) {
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

    /// The stops the walk visits: prev, then next — fixed, so never empty.
    private var walkStops: [Stop] {
        [.prev, .next]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .prev: TomIdentifiers.calendarPrev
        case .next: TomIdentifiers.calendarNext
        }
    }

    /// The stop's real action, which is the button's action: shifting the
    /// grid one month. No stale-state reading is possible here — the stops
    /// name no rows, so a walk racing a reload shifts whichever month is up.
    private func activate(_ stop: Stop) {
        switch stop {
        case .prev: shift(months: -1)
        case .next: shift(months: 1)
        }
    }
    #endif
}
