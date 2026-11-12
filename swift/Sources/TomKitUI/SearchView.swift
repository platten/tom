import SwiftUI
import TomKit

/// The search screen — the old search screen ported: one field over three
/// groups, and every hit drills to the person it belongs to. The sentences
/// are the old app's verbatim ("Type to search everything TOM remembers."; the
/// no-match line reading the *untrimmed* query as the old app's did; group headers
/// drawn only over non-empty groups), and the item card keeps the old app's shape
/// where the title IS the snippet (the old search screen) over the
/// `_itemLabel` subtitle — the search wording (`open/done/carried · pinned ·
/// person <id>`), not the person detail's `new`/`carried ×n`, which is a
/// different old-app site and stays there.
///
/// The query and its results live on `AppModel` rather than in this view
/// because the old app's screen stayed mounted under a pushed person route while
/// the native switch unmounts it: state held by the view would be wiped by
/// every drill, and the old app's back-out showed the old list. Here the list is
/// rebuilt from what the model kept.
///
/// ⌘F is one command with two answers, which is what the router's
/// last-claim rule is for: while this screen is up, its own claim bumps
/// `searchFocusTick` — the caret, the old app's `_answerSearch` — and everywhere
/// else the shell's floor claim selects the section. A tick rather than a
/// stored handler because a closure kept on the model would focus a *copy*
/// of this view (the ledger's stored-copy trap), while the view's own
/// `onChange` writes on the live instance.
///
/// Focus: the field takes real keyboard focus on appear — a launch-time
/// grant, the one grant this SDK lands, where every write after a
/// programmatic split navigation is refused (the Task 10 spike rulings;
/// the flow tests launch into search through `TOM_TEST_SECTION` for
/// exactly this reason). Rows are PeopleView's shape — an identified,
/// focusable container and not a `Button` wrapper, because wrapping a row
/// in a Button swallows its words from the AX `value` channel (the Task 11
/// finding) — so Return fires a hit, a tap fires it too (the old app's card
/// `onTap`), and the debug walk can park on one.
@MainActor
public struct SearchView: View {
    @Bindable private var model: AppModel

    @FocusState private var focused: Stop?
    /// Held while this screen is the one showing — the screen's own answer
    /// to ⌘F, on the DueView claim pattern.
    @State private var claim: TomClaim?
    #if DEBUG
    @State private var focusToken: UUID?
    @State private var walkedStop: Stop?
    #endif

    /// The walk's stops in body order: the field, then every hit rendered.
    /// Rebuilt each hop, because a new query replaces the whole list
    /// underneath a walk that remembered a count would be walking a lie.
    private enum Stop: Hashable {
        case query
        case personHit(Int64)
        case meetingHit(Int64)
        case itemHit(Int64)
    }

    public init(model: AppModel) {
        self._model = Bindable(model)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // The screen's own identifier, so "the detail shows search" is
                // a thing a test can wait for and assert gone — the placeholder
                // this view replaced carried it, and the live view must keep
                // carrying it (the shell's swap test reads exactly this). The old app's
                // search screen carried no screen-level key to inherit, and this
                // screen has no heading to carry the id the way DueView's does;
                // it rides an invisible leaf instead, the `focus-report`'s shape
                // — not the content container, because an identifier on a
                // container hides everything inside it from the tests'
                // identifier lookup on this SDK (the field went unfound in all
                // three flow tests the day one was hung there).
                Text("search")
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.search)
                TextField(
                    "Search people, meetings, items",
                    text: $model.searchQuery,
                    prompt: Text("Search people, meetings, items")
                )
                .labelsHidden()
                .accessibilityIdentifier(TomIdentifiers.query)
                .focused($focused, equals: .query)
                #if DEBUG
                // The person form's sheet stacks above this screen (the shell
                // hosts it), so the report yields while that sheet is open —
                // PeopleView's gate shape, without its archive sheet, which
                // this screen does not own. One visible report at a time.
                if !model.personFormPresented {
                    Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
                if let results = model.searchResults {
                    if results.people.isEmpty && results.meetings.isEmpty
                        && results.items.isEmpty
                    {
                        Text("No matches for \"\(model.searchQuery)\".")
                    }
                    if !results.people.isEmpty {
                        Text("People").font(.title3)
                        ForEach(results.people, id: \.person.id) { hit in
                            personRow(hit)
                        }
                    }
                    if !results.meetings.isEmpty {
                        Text("Meetings").font(.title3)
                        ForEach(results.meetings, id: \.meeting.id) { hit in
                            meetingRow(hit)
                        }
                    }
                    if !results.items.isEmpty {
                        Text("Action items").font(.title3)
                        ForEach(results.items, id: \.item.id) { hit in
                            itemRow(hit)
                        }
                    }
                } else {
                    Text("Type to search everything TOM remembers.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            // Real focus first — the old app's autofocus, and the launch-time grant
            // lands while this frame is still the first one. Then the
            // logical walk parks on the field, and then the screen claims
            // its own ⌘F, as the old app's `initState` did.
            focused = .query
            #if DEBUG
            walkedStop = .query
            focusToken = model.claimTestFocus()
            #endif
            claim = model.router.claim([
                .search: { model.requestSearchFocus() }
            ])
        }
        .onDisappear {
            // First, and unconditionally — the router must not be left
            // holding handlers bound to a view that has gone; the shell's
            // floor claim answers ⌘F again from here on.
            claim?.release()
            claim = nil
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
        }
        // Query state on the model, so every write here re-reads: the search
        // runs on every keystroke, as the old app's `onChanged` did, with no submit
        // handler on the field — the old app had none either.
        .onChange(of: model.searchQuery) { _, _ in
            model.runSearch()
        }
        // The caret: production behavior, not a debug channel — ⌘F while
        // this screen is up takes the field, whoever pressed it (the screen's
        // own claim, or anything else that bumps the tick).
        .onChange(of: model.searchFocusTick) { _, _ in
            focused = .query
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

    /// The old app's person card: the name, the snippet under it, and the person
    /// opening on tap.
    @ViewBuilder
    private func personRow(_ hit: PersonHit) -> some View {
        hitRow(
            identifier: TomIdentifiers.searchHitPerson(personId: hit.person.id),
            icon: "person",
            stop: .personHit(hit.person.id),
            fire: { model.showPerson(id: hit.person.id) }
        ) {
            Text(hit.person.name)
            SnippetText(raw: hit.snippet)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// The old app's meeting card: summary, then the snippet and the date stacked
    /// as its subtitle column had them; the tap opens the meeting's person.
    @ViewBuilder
    private func meetingRow(_ hit: MeetingHit) -> some View {
        hitRow(
            identifier: TomIdentifiers.searchHitMeeting(meetingId: hit.meeting.id),
            icon: "handshake",
            stop: .meetingHit(hit.meeting.id),
            fire: { model.showPerson(id: hit.meeting.personId) }
        ) {
            Text(hit.meeting.summary)
            SnippetText(raw: hit.snippet)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(ymdHm(hit.meeting.occurredAt))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// The old app's item card, whose title IS the snippet (the old search screen)
    /// over the label line, and whose tap opens the item's person.
    @ViewBuilder
    private func itemRow(_ hit: ItemHit) -> some View {
        hitRow(
            identifier: TomIdentifiers.searchHitItem(itemId: hit.item.id),
            icon: "checklist",
            stop: .itemHit(hit.item.id),
            fire: { model.showPerson(id: hit.item.personId) }
        ) {
            SnippetText(raw: hit.item.text)
            Text(itemLabel(hit.item))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// The row shape PeopleView's rows carry — an identified, focusable
    /// container, Return firing the hit and a tap firing it too — shared by
    /// the three kinds so the identifier/focus/key-press chain is written
    /// once. The `fire` closure captures the model reference and the hit it
    /// renders; hits live only in the view, which is where per-render
    /// closures belong (the stored-copy trap is about handlers kept on the
    /// model, not about handlers the view owns).
    @ViewBuilder
    private func hitRow<Content: View>(
        identifier: String,
        icon: String,
        stop: Stop,
        fire: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                content()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityIdentifier(identifier)
        .focusable()
        .focused($focused, equals: stop)
        .onKeyPress(.return) {
            fire()
            return .handled
        }
        .onTapGesture { fire() }
    }

    /// The old app's `_itemLabel`: the status word, `pinned` when pinned, and the
    /// `person <id>` tail, joined by the old app's " · ".
    private func itemLabel(_ item: ActionItem) -> String {
        let status: String
        switch item.status {
        case .open: status = "open"
        case .done: status = "done"
        case .carried: status = "carried"
        }
        var parts = [status]
        if item.pinned { parts.append("pinned") }
        parts.append("person \(item.personId)")
        return parts.joined(separator: " · ")
    }

    #if DEBUG
    /// The stops the walk visits: the field, then every rendered hit in
    /// group order — rebuilt each hop, as RecordView rebuilds its item rows,
    /// because a new query replaces the whole list underneath the walk.
    private func advanceWalk() {
        var stops: [Stop] = [.query]
        if let results = model.searchResults {
            for hit in results.people { stops.append(.personHit(hit.person.id)) }
            for hit in results.meetings { stops.append(.meetingHit(hit.meeting.id)) }
            for hit in results.items { stops.append(.itemHit(hit.item.id)) }
        }
        let index = walkedStop.flatMap { stop in stops.firstIndex(of: stop) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .query: TomIdentifiers.query
        case .personHit(let id): TomIdentifiers.searchHitPerson(personId: id)
        case .meetingHit(let id): TomIdentifiers.searchHitMeeting(meetingId: id)
        case .itemHit(let id): TomIdentifiers.searchHitItem(itemId: id)
        }
    }

    /// The hit's real action: a person hit opens its person directly, a
    /// meeting or item hit reads its person back out of the results the row
    /// was drawn from — a walk racing a fresh query finds nothing and does
    /// nothing rather than firing a stale id (PeopleView's archive-lookup
    /// precedent).
    private func activateWalked() {
        switch walkedStop {
        case .query: focused = .query
        case .personHit(let id): model.showPerson(id: id)
        case .meetingHit(let id):
            guard let hit = model.searchResults?.meetings.first(where: {
                $0.meeting.id == id
            }) else { return }
            model.showPerson(id: hit.meeting.personId)
        case .itemHit(let id):
            guard let hit = model.searchResults?.items.first(where: {
                $0.item.id == id
            }) else { return }
            model.showPerson(id: hit.item.personId)
        case nil: break
        }
    }
    #endif
}
