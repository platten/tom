import SwiftUI
import TomKit

/// The calendar feeds screen — the Settings window's Feeds tab: the feeds
/// TOM keeps and what landed from them in the next fourteen days, as one
/// list in two sections. It lives in the Settings window rather than the
/// main window's sidebar, because it is a window-sized list, not a screen
/// the shell's rail row points at. Adding a feed is a sheet
/// (`AddFeedView`, from the Add Feed button or ⌘⇧F while this tab is up)
/// and the check interval is the General tab (`SettingsView`). The sentences
/// are long-standing tested prose — the empty lines "Nothing synced yet."
/// and "Nothing on the calendar soon.", and the subtitle segments joined by
/// " · " with both stamps ("synced" and "checked", because they answer
/// different questions).
///
/// The actions row above the list holds the screen's two actions: Add Feed,
/// and "Fetch all URL feeds" — disabled while a pass runs, drawn only when
/// a URL feed exists, because a fetch-all over a list with nothing fetchable
/// is a lie.
///
/// Identifier placement follows the container-promotion ruling that an
/// identifier on a content container promotes it to one AX element whose
/// value carries its descendants' words, hiding the children from individual
/// lookup: the feed row's id therefore rides the label-and-subtitle group,
/// while the per-feed refresh button — which the walk reaches
/// *individually* — is its sibling outside the promoted group and carries
/// its own id; event rows carry no id at all, so each one's summary survives
/// as its own exact AX value. The screen's own `feeds` id rides the first
/// section's title row, a leaf.
///
/// The add form's identity draft (label, kind, source) lives here and is
/// lent to the sheet, so after a sync the next paste for the same feed
/// edits the identity instead of retyping it. ⌘⇧F while this screen is up
/// opens the sheet, or — when it is already open — puts the caret back on
/// its label (`feedsFocusTick`, heard by both). The debug walk visits the
/// tab's actions row, then each URL feed's refresh control as feeds arrive;
/// each activation is the stop's real action.
@MainActor
public struct FeedsView: View {
    private let model: AppModel

    /// The add sheet's identity draft — see the type's doc.
    @State private var label = ""
    @State private var source = ""
    @State private var kind: FeedSourceKind = .url
    @State private var addPresented = false

    @State private var feeds: [CalendarFeed] = []
    @State private var events: [CalendarEvent] = []
    /// Held while this screen is the one showing — the feeds screen's own
    /// answers to ⌘⇧F and ⌘R, on DueView's claim pattern.
    @State private var claim: TomClaim?
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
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

    /// The walk's stops: the actions row's Add Feed, its fetch-all while any
    /// URL feed exists, then each URL feed's fetch — rebuilt each hop,
    /// because a sync adds a row and a fetchable control, and a walk that
    /// remembered the old count would be walking a lie.
    private enum Stop: Hashable {
        case add, refreshAll
        case refresh(Int64)
    }

    public init(model: AppModel) {
        self.model = model
    }

    private var hasUrlFeed: Bool {
        feeds.contains(where: { $0.sourceKind == .url })
    }

    /// The tab's two actions, in the row above the list — the toolbar's
    /// buttons, drawn in the content now that the Settings window has no
    /// toolbar. Add Feed always rides; Fetch all URL feeds is drawn only
    /// when a URL feed exists, and is disabled while a pass runs — the
    /// same gating the toolbar carried.
    private var actionsRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    addPresented = true
                } label: {
                    Label("Add Feed", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a calendar feed")
                .accessibilityIdentifier(TomIdentifiers.addFeed)
                if hasUrlFeed {
                    Button {
                        fetchAll()
                    } label: {
                        Label("Fetch all URL feeds", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Fetch all URL feeds")
                    .disabled(model.refresher.running)
                    .accessibilityIdentifier(TomIdentifiers.refreshAll)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            actionsRow
            // Each section keys its rows by kind as well as id: feed 1 and event
            // 1 share a number, and one List keyed on the bare ids drew event 1
            // as a second copy of feed 1's row (watched on this screen's AX
            // dump, the event's summary nowhere in it).
            List {
                Section {
                    // The section's title is its first row, not a List section
                    // header: a header bridges as an AX heading that vends
                    // neither value nor label on this SDK (the Batch 3 dump — an
                    // accessibilityLabel and the built-in Section title both
                    // left it nameless), so VoiceOver would have read nothing.
                    // As a row it reads its words, and the screen's id rides it.
                    SectionHeader("Feeds")
                        .accessibilityIdentifier(TomIdentifiers.feeds)
                        .listRowSeparator(.hidden)
                    if feeds.isEmpty {
                        Text("Nothing synced yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(feeds, id: \.listKey) { feed in
                        feedRow(feed)
                    }
                }
                Section {
                    SectionHeader("Next 14 days")
                        .listRowSeparator(.hidden)
                    if events.isEmpty {
                        Text("Nothing on the calendar soon.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(events, id: \.listKey) { event in
                        eventRow(event)
                    }
                }
            }
            .listStyle(.inset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if DEBUG
        // The report rides over the list rather than in it, so it is never a
        // row. It yields while a sheet stacks above this screen — the person
        // form the shell hosts, or this screen's own add sheet — so only one
        // report is visible at a time.
        .overlay(alignment: .topLeading) {
            if !model.personFormPresented && !addPresented, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .sheet(isPresented: $addPresented) {
            AddFeedView(
                model: model,
                label: $label,
                source: $source,
                kind: $kind,
                synced: { reload() }
            )
        }
        .onAppear {
            // The screen claims its two commands before the first read
            // (DueView's rule: the keys work the instant the window opens),
            // and then it reads; the walk's park and its claim follow beside
            // that, through `FocusWalkModifier` on this chain.
            claim = model.router.claim([
                .calendarFeeds: { model.requestFeedsFocus() },
                .refreshFeeds: { await model.refreshFeedsFromFeeds() }
            ])
            reload()
        }
        .onDisappear {
            // First, and unconditionally — the router must not be left
            // holding handlers bound to a view that has gone; the shell's
            // floor answers both commands again from here on.
            claim?.release()
            claim = nil
        }
        // ⌘⇧F while this screen is up opens the add sheet; when the sheet is
        // already open, the sheet hears the same tick and takes the caret.
        .onChange(of: model.feedsFocusTick) { _, _ in
            addPresented = true
        }
        // Every attempt re-reads this screen: an automatic pass changes the
        // very rows and stamps shown here, and once the pass is over is when
        // the stamps have arrived (the per-feed spinner toggling mid-pass
        // would re-read to change nothing — DueView's settling rule).
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.settings, stops: { walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// One synced feed: the label and the identity it is filed under, both
    /// stamps, and — for URL feeds only, because file feeds keep pasting —
    /// the fetch control. The label-and-subtitle group carries the row's id
    /// (the container-promotion ruling makes its AX value carry these
    /// words); the fetch control is a sibling outside that group so it
    /// stays individually reachable, which is how the walk finds a specific
    /// feed's fetch while the row reads as one thing.
    @ViewBuilder
    private func feedRow(_ feed: CalendarFeed) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(feed.label)
                Text(feedSubtitle(feed))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier(TomIdentifiers.feed(feedId: feed.id))
            Spacer(minLength: 0)
            if feed.sourceKind == .url {
                if model.refresher.busyIds.contains(feed.id) {
                    // The spinner is the refresher's state, not this screen's:
                    // an automatic pass shows up here as it runs, and while it
                    // does there is no second fetch to press.
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        refresh(feed)
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Fetch \(feed.source)")
                    .accessibilityIdentifier(TomIdentifiers.refresh(feedId: feed.id))
                    .focusable()
                    .focused($focused, equals: .refresh(feed.id))
                    .onKeyPress(.return) {
                        refresh(feed)
                        return .handled
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// One event row: the summary, then the range and the feed it came from.
    /// No identifier and no focus stop, deliberately: an identifier here
    /// would promote the row and swallow the summary's exact value that the
    /// flow tests match one moved event by, and an event row has never been
    /// tappable either.
    @ViewBuilder
    private func eventRow(_ event: CalendarEvent) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary)
                Text(eventSubtitle(event))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    /// The subtitle: kind word and source, then "synced" only when there is
    /// a sync to date, then "checked" only when there is an attempt. The
    /// two stamps answer "changed then" and "looked then", and a feed whose
    /// server keeps answering 304 needs both to be distinguishable from a
    /// dead source.
    private func feedSubtitle(_ feed: CalendarFeed) -> String {
        let kindWord = feed.sourceKind == .url ? "URL" : "file"
        var line = "\(kindWord) · \(feed.source)"
        if let synced = feed.lastSyncAt {
            line += " · synced \(ymdHm(synced))"
        }
        if let checked = feed.lastCheckedAt {
            line += " · checked \(ymdHm(checked))"
        }
        return line
    }

    /// The event subtitle: the start, the end when the feed gave one, and the
    /// feed's label — or the `feed <id>` fallback when the label is gone but
    /// the event outlived it.
    private func eventSubtitle(_ event: CalendarEvent) -> String {
        var line = ymdHm(event.startAt)
        if let end = event.endAt {
            line += " – \(ymdHm(end))"
        }
        let label = feeds.first { $0.id == event.feedId }?.label ?? "feed \(event.feedId)"
        return "\(line) · \(label)"
    }

    /// One feed, now — the same attempt the schedule makes, forced past the
    /// freshness rule. The attempt never throws, so its line carries the
    /// answer either way; the red-versus-ordinary branch lives in
    /// `AppModel.refreshOneFeedFromFeeds`, where a unit test pins it.
    private func refresh(_ feed: CalendarFeed) {
        Task {
            await model.refreshOneFeedFromFeeds(feed)
            // The attempt re-reads this screen — the stamps and event rows
            // it just moved are what this screen shows.
            reload()
        }
    }

    /// Every fetchable feed at once. The pass is forced, and the pass's own
    /// settling re-reads this screen through the running observer, so no
    /// second reload waits here; the joined red-versus-ordinary reporting
    /// lives in `AppModel.refreshAll`, where the units pin it.
    private func fetchAll() {
        Task { await model.refreshAll() }
    }

    /// Reload: feeds and near events, read on every load.
    private func reload() {
        do {
            feeds = try model.service.listFeeds()
            events = try model.service.upcomingEvents(withinDays: 14)
        } catch {
            // The screen showing nothing is a problem, not an ordinary
            // sentence.
            model.publishProblem("\(error)")
        }
    }

    #if DEBUG
    /// The stops the walk visits: Add Feed, fetch-all while a URL feed
    /// exists, then every URL feed's fetch — derived from the rows the body
    /// just drew. It begins with Add Feed and is therefore never empty.
    private var walkStops: [Stop] {
        var stops: [Stop] = [.add]
        if hasUrlFeed {
            stops.append(.refreshAll)
        }
        for feed in feeds where feed.sourceKind == .url {
            stops.append(.refresh(feed.id))
        }
        return stops
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .add: TomIdentifiers.addFeed
        case .refreshAll: TomIdentifiers.refreshAll
        case .refresh(let id): TomIdentifiers.refresh(feedId: id)
        }
    }

    /// The stop's real action: Add Feed opens the sheet, fetch-all fetches
    /// them all, and a fetch control fetches its feed — read back out of the
    /// rows the screen actually drew, so a walk racing a reload finds
    /// nothing and does nothing rather than fetching a stale id
    /// (SearchView's precedent).
    private func activate(_ stop: Stop) {
        switch stop {
        case .add: addPresented = true
        case .refreshAll: fetchAll()
        case .refresh(let id):
            guard let feed = feeds.first(where: { $0.id == id }) else { return }
            refresh(feed)
        }
    }
    #endif
}

private extension CalendarFeed {
    /// The row key inside the feeds screen's one List — see its body.
    var listKey: String { "feed-\(id)" }
}

private extension CalendarEvent {
    var listKey: String { "event-\(id)" }
}
