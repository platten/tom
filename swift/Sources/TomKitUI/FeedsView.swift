import SwiftUI
import TomKit

/// The calendar feeds screen — the old feeds screen ported: paste (or read) an
/// ICS text, keep it under a label + source identity, and see what landed.
/// The sentences are the old app's verbatim — the field labels and hints, the
/// refusal "Label, source and ICS text are all needed", the empty lines
/// "Nothing synced yet." and "Nothing on the calendar soon.", the subtitle
/// segments joined by " · " with both stamps ("synced" and "checked", because
/// they answer different questions), and the interval list `(null, Never)`
/// through `(1440, Every day)` with the old app's own comment on why a handful of
/// choices beats a number field. The sync button reuses the core's pure
/// import path (`syncFeed` with no etag), clears only the ICS field on
/// success — the identity stays edited, not retyped — and reports
/// "label: N inserted, M updated" exactly as the old app's snack bar did; a
/// refusal publishes the core's own sentence.
///
/// The check-interval picker keeps the old app's store-first rule through a custom
/// binding: `chooseFeedInterval` writes the store and only returns whether
/// it took, and the picker moves on the yes — "a dropdown that moved to
/// something the store refused would be a promise this app does not keep,
/// and the next launch would quietly put it back". What the store holds
/// that is not one of the offered choices — a hand-edited 90 — is inserted
/// at index 0 and shown as itself, exactly like the old app's `_intervalItems`,
/// because a picker whose current value is missing from its items cannot
/// show it.
///
/// Identifier placement follows the ledger's ruling that an identifier on a
/// content container promotes it to one AX element whose value carries its
/// descendants' words, hiding the children from individual lookup: the feed
/// row's id therefore rides the label-and-subtitle group (a later task
/// clicks that), while the per-feed refresh button — which the walk reaches
/// *individually* — is its sibling outside the promoted group and carries
/// its own id; and event rows carry no id at all, so each one's summary
/// survives as its own exact AX value.
///
/// Focus is SearchView's: the label field takes real keyboard focus on
/// appear (the launch-time grant — every write after a programmatic split
/// navigation is refused on this SDK, which is why the flow tests launch
/// into feeds through `TOM_TEST_SECTION`), ⌘⇧F while this screen is up
/// takes that field through `feedsFocusTick`, and the debug walk adds each
/// URL feed's refresh control to its stops as feeds arrive. The walk's
/// activation is each stop's real action: fields take focus, the sync
/// button syncs, a refresh control fetches its one feed, and the heading's
/// fetch-all control fetches them all.
@MainActor
public struct FeedsView: View {
    private let model: AppModel

    /// The per-attempt text — the old app's three controllers. The old app cleared only
    /// the ICS field after a sync; the label and source describe the feed
    /// that was just written and stay for the next paste to edit.
    @State private var label = ""
    @State private var source = ""
    @State private var ics = ""
    @State private var kind: FeedSourceKind = .url

    @State private var feeds: [CalendarFeed] = []
    @State private var events: [CalendarEvent] = []
    @State private var minutes: Int64?
    /// Held while this screen is the one showing — the feeds screen's own
    /// answers to ⌘⇧F and ⌘R, on DueView's claim pattern.
    @State private var claim: TomClaim?
    @FocusState private var focused: Stop?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
    #endif

    /// The walk's stops in body order: the form's controls, the interval,
    /// the heading's fetch-all control while any URL feed exists, then each
    /// URL feed's fetch — rebuilt each hop, as SearchView rebuilds its hits,
    /// because syncing a pasted feed adds a row and a fetchable heading
    /// control — and a walk that remembered the old count would be walking
    /// a lie.
    private enum Stop: Hashable {
        case label, kind, source, ics, sync, interval, refreshAll
        case refresh(Int64)
    }

    /// The old app's `_intervals` word for word. The bounds the store enforces are
    /// wider than this list on purpose — the old app's note is the reason, not a
    /// paraphrase: what a person may pick and what the app is able to keep
    /// are two different questions.
    private static let intervals: [(minutes: Int64?, label: String)] = [
        (nil, "Never"),
        (15, "Every 15 minutes"),
        (60, "Every hour"),
        (360, "Every 6 hours"),
        (1440, "Every day"),
    ]

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField(
                    "Label",
                    text: $label,
                    prompt: Text("e.g. Work calendar")
                )
                .accessibilityIdentifier(TomIdentifiers.feedLabel)
                .focused($focused, equals: .label)
                Picker("Kind", selection: $kind) {
                    Text("URL").tag(FeedSourceKind.url)
                    Text("File").tag(FeedSourceKind.file)
                }
                .labelsHidden()
                .accessibilityIdentifier(TomIdentifiers.feedKind)
                // `focusable` because a popup takes keyboard focus on its own
                // neither, the way the buttons and rows had to learn: every
                // stop of the walk is a real focus target, which is what makes
                // an activation's focus write land — pressing the interval
                // popup without it failed on exactly this.
                .focusable()
                .focused($focused, equals: .kind)
                TextField(
                    "Source",
                    text: $source,
                    prompt: Text("Feed URL or .ics path — the identity it is filed under")
                )
                .accessibilityIdentifier(TomIdentifiers.feedSource)
                .focused($focused, equals: .source)
                Text("ICS contents").font(.title3)
                TextEditor(text: $ics)
                    .frame(minHeight: 140)
                    .accessibilityIdentifier(TomIdentifiers.feedIcs)
                    .focused($focused, equals: .ics)
                Button("Sync feed") { sync() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(TomIdentifiers.sync)
                    .focusable()
                    .focused($focused, equals: .sync)
                #if DEBUG
                // The person form's sheet stacks above this screen (the shell
                // hosts it), so the report yields while that sheet is open —
                // SearchView's gate, and only one visible report at a time.
                if !model.personFormPresented {
                    Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
                // The app's own schedule, above the feeds it applies to — one
                // interval for all of them, as the old app reasoned: a per-feed
                // choice would be five settings to find.
                Picker("Check URL feeds", selection: intervalChoice) {
                    ForEach(intervalOptions, id: \.label) { option in
                        Text(option.label).tag(option.minutes)
                    }
                }
                .accessibilityIdentifier(TomIdentifiers.feedInterval)
                .focusable()
                .focused($focused, equals: .interval)
                Text("How often TOM fetches on its own")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // The heading row. The screen's own identifier stays on the
                // heading Text — a leaf, never the container: an identifier
                // on the HStack would hide every field below from the tests'
                // identifier lookup (the ledger's ruling). The old app drew the
                // fetch-all control in the app-bar toolbar (`refresh-all`,
                // an IconButton disabled while a pass runs); the native
                // shell has no per-screen app bar, so it rides this row as
                // a labelled button, drawn only when a URL feed exists —
                // The old app's `if (_feeds.any((f) => f.sourceKind == .url))`,
                // because a fetch-all over a list with nothing fetchable
                // is a lie.
                HStack {
                    Text("Feeds")
                        .font(.title2.weight(.semibold))
                        .accessibilityIdentifier(TomIdentifiers.feeds)
                    Spacer()
                    if feeds.contains(where: { $0.sourceKind == .url }) {
                        Button("Fetch all URL feeds") { fetchAll() }
                            .disabled(model.refresher.running)
                            .accessibilityIdentifier(TomIdentifiers.refreshAll)
                            .focusable()
                            .focused($focused, equals: .refreshAll)
                            .onKeyPress(.return) {
                                fetchAll()
                                return .handled
                            }
                    }
                }
                if feeds.isEmpty {
                    Text("Nothing synced yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(feeds, id: \.id) { feed in
                    feedRow(feed)
                }
                Text("Next 14 days")
                    .font(.title2.weight(.semibold))
                if events.isEmpty {
                    Text("Nothing on the calendar soon.")
                        .foregroundStyle(.secondary)
                }
                ForEach(events, id: \.id) { event in
                    eventRow(event)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            // Real focus first — the old app's screen handed its first field the
            // caret, and the launch-time grant lands while this frame is
            // still the first one. Then the walk parks on the label, the
            // screen claims its two commands before the first read (DueView's
            // rule: the keys work the instant the window opens), and then it
            // reads, as the old app's `initState` did.
            focused = .label
            #if DEBUG
            walkedStop = .label
            focusToken = model.claimTestFocus()
            #endif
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
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
        }
        // The caret: production behavior — ⌘⇧F while this screen is up puts
        // the caret on the label, whoever pressed it (the screen's own claim
        // bumps the tick; the tick stands where a stored closure cannot).
        .onChange(of: model.feedsFocusTick) { _, _ in
            focused = .label
        }
        // Every attempt re-reads this screen, as the old app's refresher listener
        // did: an automatic pass changes the very rows and stamps shown here,
        // and once the pass is over is when the stamps have arrived (the
        // per-feed spinner toggling mid-pass would re-read to change
        // nothing — DueView's settling rule).
        .onChange(of: model.refresher.running) { _, running in
            if !running { reload() }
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

    /// One synced feed: the label and the identity it is filed under, both
    /// stamps, and — for URL feeds only, because file feeds keep pasting —
    /// the fetch control. The label-and-subtitle group carries the row's id
    /// (the ledger's container-promotion ruling makes its AX value carry
    /// these words); the fetch control is a sibling outside that group so it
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

    /// The old app's event card: the summary, then the range and the feed it came
    /// from. No identifier and no focus stop, deliberately: an identifier
    /// here would promote the row and swallow the summary's exact value that
    /// the flow tests match one moved event by, and the old app's tile was not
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

    /// The old app's subtitle: kind word and source, then "synced" only when there
    /// is a sync to date, then "checked" only when there is an attempt. The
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

    /// The old app's event subtitle: the start, the end when the feed gave one, and
    /// the feed's label — or the old app's `feed <id>` fallback when the label is
    /// gone but the event outlived it.
    private func eventSubtitle(_ event: CalendarEvent) -> String {
        var line = ymdHm(event.startAt)
        if let end = event.endAt {
            line += " – \(ymdHm(end))"
        }
        let label = feeds.first { $0.id == event.feedId }?.label ?? "feed \(event.feedId)"
        return "\(line) · \(label)"
    }

    /// The old app's `_sync`: all three fields trimmed and required (the ICS only
    /// for blankness — the text itself goes to the parser as pasted), the
    /// core's pure import path, then the old app's order: clear the ICS, re-read,
    /// and report the counts. A throw publishes the core's own sentence —
    /// the whole `err` envelope text, the wire's user-facing authority.
    private func sync() {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLabel.isEmpty || trimmedSource.isEmpty
            || ics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            model.publish("Label, source and ICS text are all needed")
            return
        }
        do {
            let outcome = try model.service.syncFeed(
                label: trimmedLabel,
                kind: kind,
                source: trimmedSource,
                icsText: ics,
                etag: nil
            )
            ics = ""
            reload()
            model.publish(
                "\(trimmedLabel): \(outcome.report.inserted) inserted, \(outcome.report.updated) updated"
            )
        } catch {
            // The old app's `_sync` catch was a `showError` (the old feeds screen)
            // — a throw here is a problem, not an ordinary sentence.
            model.publishProblem("\(error)")
        }
    }

    /// One feed, now — the same attempt the schedule makes, forced past the
    /// freshness rule. The attempt never throws, so its line carries the
    /// answer either way; the red-versus-ordinary branch the old app's `_refreshFeed`
    /// made on the attempt lives in `AppModel.refreshOneFeedFromFeeds`,
    /// where a unit test pins it.
    private func refresh(_ feed: CalendarFeed) {
        Task {
            await model.refreshOneFeedFromFeeds(feed)
            // The attempt re-reads this screen as the old app's listener did — the
            // stamps and event rows it just moved are what this screen shows.
            reload()
        }
    }

    /// Every fetchable feed at once — the old app's `_refreshAll` button press. The
    /// pass is forced, and the pass's own settling re-reads this screen
    /// through the running observer, so no second reload waits here; the
    /// joined red-versus-ordinary reporting lives in `AppModel.refreshAll`,
    /// where the units pin it.
    private func fetchAll() {
        Task { await model.refreshAll() }
    }

    /// The old app's `_load`: feeds, near events, and the interval as the store
    /// keeps it — read on every load rather than kept only in this screen's
    /// memory, so a second screen or the next launch cannot show a different
    /// answer than the schedule is running on.
    private func reload() {
        do {
            feeds = try model.service.listFeeds()
            events = try model.service.upcomingEvents(withinDays: 14)
        } catch {
            // The old app's `_load` reported through `showError`
            // (the old feeds screen) — the screen showing nothing is a
            // problem, not an ordinary sentence.
            model.publishProblem("\(error)")
            return
        }
        // The old app's `_load` let a settings throw take the frame with it; here
        // an unreadable store answers "never", which is `startSchedule`'s
        // own flattening rather than a second sentence.
        minutes = (try? model.service.feedRefreshMinutes()) ?? nil
    }

    /// The offered choices plus whatever number the store is holding that is
    /// not one of them, inserted at the old app's index 0 — the picker has to be
    /// able to show its own current value, and the store keeps what a
    /// hand-edited file put there instead of throwing it away.
    private var intervalOptions: [(minutes: Int64?, label: String)] {
        var options = Self.intervals
        if let minutes, !options.contains(where: { $0.minutes == minutes }) {
            options.insert((minutes, "Every \(minutes) minutes"), at: 0)
        }
        return options
    }

    /// The old app's `_chooseMinutes` as a binding: the store is written FIRST, and
    /// the picker's value moves only after the store accepted — on a refusal
    /// nothing is reassigned, the getter still answers the old number, and
    /// the live schedule was never touched. The schedule itself re-arms
    /// inside `chooseFeedInterval` through the store read.
    private var intervalChoice: Binding<Int64?> {
        Binding(
            get: { minutes },
            set: { choice in
                if model.chooseFeedInterval(minutes: choice) {
                    minutes = choice
                }
            }
        )
    }

    #if DEBUG
    /// The stops the walk visits: the form's controls in body order, the
    /// interval, then every URL feed's fetch — rebuilt each hop, because a
    /// successful sync adds a fetchable row underneath a walk that had
    /// counted the old set.
    private func advanceWalk() {
        var stops: [Stop] = [.label, .kind, .source, .ics, .sync, .interval]
        if feeds.contains(where: { $0.sourceKind == .url }) {
            stops.append(.refreshAll)
        }
        for feed in feeds where feed.sourceKind == .url {
            stops.append(.refresh(feed.id))
        }
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .label: TomIdentifiers.feedLabel
        case .kind: TomIdentifiers.feedKind
        case .source: TomIdentifiers.feedSource
        case .ics: TomIdentifiers.feedIcs
        case .sync: TomIdentifiers.sync
        case .interval: TomIdentifiers.feedInterval
        case .refreshAll: TomIdentifiers.refreshAll
        case .refresh(let id): TomIdentifiers.refresh(feedId: id)
        }
    }

    /// The stop's real action: fields and pickers take the caret (the same
    /// focus write the launch-time grant proved), the sync button syncs what
    /// the form holds, and a fetch control fetches — reading the feed back
    /// out of the rows the screen actually drew, so a walk racing a reload
    /// finds nothing and does nothing rather than fetching a stale id
    /// (SearchView's precedent).
    private func activateWalked() {
        switch walkedStop {
        case .label: focused = .label
        case .kind: focused = .kind
        case .source: focused = .source
        case .ics: focused = .ics
        case .sync: sync()
        case .interval: focused = .interval
        case .refreshAll: fetchAll()
        case .refresh(let id):
            guard let feed = feeds.first(where: { $0.id == id }) else { return }
            refresh(feed)
        case nil: break
        }
    }
    #endif
}
