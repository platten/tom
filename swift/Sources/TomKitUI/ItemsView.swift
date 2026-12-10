import SwiftUI
import TomKit

/// The Items screen — the rail's row between Due and Calendar: every open
/// action item from every person, the core's own priority order (pinned
/// first, then carry count, then oldest), each row named after its person
/// and carrying the four buttons the person-detail card has always had.
/// The note, when there is one, is the row's third line; the edit sheet is
/// the one that writes it.
///
/// This is an items queue, not a people queue: a row is pressed by typing at
/// it the way the due queue is — the screen keeps no per-row keyboard focus
/// of its own beyond the buttons, which are the focus stops Return fires,
/// and the debug walk joins them the way PersonDetailView's does. A row's
/// Complete and Carry over are the two resolutions; Pin and Edit ride along
/// because the person card's row has always carried all four, and a second
/// vocabulary for the same buttons would be a second bug surface.
@MainActor
public struct ItemsView: View {
    private let model: AppModel

    @State private var items: [ActionItem] = []
    /// Person id → name, archived included: an archived person can still
    /// hold open items, and this screen is where they stay visible.
    @State private var names: [Int64: String] = [:]
    @State private var itemEditTarget: ItemEditTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: FocusStop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick
    /// answers — lives in `FocusWalkModifier`.
    @State private var walkedStop: FocusStop?
    /// The walk claim this screen took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this screen owns the walk — its claim is the topmost on the
    /// model's stack.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops, in the order the body declares them: each row's
    /// four buttons, complete first, the person card's own order.
    private enum FocusStop: Hashable {
        case complete(Int64), carry(Int64), pin(Int64), itemEdit(Int64)
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(items.isEmpty ? "Open items" : "Open items (\(items.count))")
                    .pageTitle()
                    .accessibilityIdentifier(TomIdentifiers.items)
                if items.isEmpty {
                    EmptyState(systemImage: "checkmark.seal", words: "Nothing open. 🎉")
                }
                // The queue as one grouped card, rows divided by inset rules —
                // the due queue's own shape, which is what this screen is.
                if !items.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 12)
                            }
                            row(item)
                        }
                    }
                    .padding(.vertical, 4)
                    .background(.background.secondary, in: tomCardShape)
                    .overlay(tomCardShape.strokeBorder(.separator.opacity(0.5)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            // Completing, carrying and pinning move rows — unless the user
            // asked for reduced motion.
            .animation(reduceMotion ? nil : .smooth, value: items.map(\.id))
        }
        #if DEBUG
        // The edit sheet stacks above this screen, so the report yields
        // while it is open — one visible report at a time. Over the page
        // rather than in it, so it takes no line of the layout.
        .overlay(alignment: .topLeading) {
            if itemEditTarget == nil, isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .navigationTitle("Items")
        .onAppear {
            reload()
        }
        // The person-detail and the record sheet write open items too —
        // and a completion here must be visible here. The revision counter
        // is the one signal the screens share.
        .onChange(of: model.dataRevision) { _, _ in
            reload()
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { focusStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
        .sheet(item: $itemEditTarget) { target in
            ItemEditView(target: target, model: model)
        }
        // The item editor carries a draft; report it so "Schedule new 1:1"
        // defers its navigation instead of unmounting the sheet away
        // (see `AppModel.setDetailSheetPresented`).
        .onChange(of: itemEditTarget != nil) { _, up in
            model.setDetailSheetPresented(up)
        }
        .onAppear { model.setDetailSheetPresented(itemEditTarget != nil) }
        // The owner disappearing (a section change removing this view) tears
        // the sheet down without the change observer running, so release the
        // wait here: a deferred Schedule must not strand behind a gone sheet.
        .onDisappear { model.setDetailSheetPresented(false) }
    }

    /// One open item: title, the state line (the person's name, then the
    /// person card's own words — `new`/`carried ×n`, then `pinned` when
    /// pinned), the note when there is one, and the four buttons. No
    /// identifier on the body, the person card's rule: the buttons keep
    /// their own ids because no ancestor overrides them.
    @ViewBuilder
    private func row(_ item: ActionItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text)
                    .fontWeight(.medium)
                Text(subtitle(item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let comment = item.comment, !comment.isEmpty {
                    Text(comment)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            // The row's one primary: labeled and bordered, the person card's
            // own ruling — the other three stay icons.
            Button {
                complete(item.id)
            } label: {
                Label("Complete", systemImage: "checkmark")
            }
            .buttonStyle(.bordered)
            .help("Complete")
            .accessibilityIdentifier(TomIdentifiers.completeItem(itemId: item.id))
            .focused($focused, equals: .complete(item.id))
            .onKeyPress(.return) {
                complete(item.id)
                return .handled
            }
            Button {
                carry(item.id)
            } label: {
                Image(systemName: "arrow.right")
            }
            .buttonStyle(.borderless)
            .help("Carry over")
            .accessibilityIdentifier(TomIdentifiers.carryItem(itemId: item.id))
            .focused($focused, equals: .carry(item.id))
            .onKeyPress(.return) {
                carry(item.id)
                return .handled
            }
            Button {
                togglePin(item.id)
            } label: {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help("Pin/unpin")
            .accessibilityIdentifier(TomIdentifiers.pinItem(itemId: item.id))
            .focused($focused, equals: .pin(item.id))
            .onKeyPress(.return) {
                togglePin(item.id)
                return .handled
            }
            Button {
                editItem(item.id)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit text")
            .accessibilityIdentifier(TomIdentifiers.editItem(itemId: item.id))
            .focused($focused, equals: .itemEdit(item.id))
            .onKeyPress(.return) {
                editItem(item.id)
                return .handled
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
        .contextMenu {
            Button("Complete") { complete(item.id) }
            Button("Carry over") { carry(item.id) }
            Button(item.pinned ? "Unpin" : "Pin") { togglePin(item.id) }
            Divider()
            Button("Edit text") { editItem(item.id) }
        }
    }

    /// The row's state line: the person's name first — this is the screen
    /// where whose item it is is the question — then the person card's own
    /// words, `new`/`carried ×n`, then `pinned` only when pinned.
    private func subtitle(_ item: ActionItem) -> String {
        var parts: [String] = [names[item.personId] ?? "Unknown"]
        parts.append(item.carriedFromId == nil ? "new" : "carried ×\(item.carryCount)")
        if item.pinned {
            parts.append("pinned")
        }
        return parts.joined(separator: " · ")
    }

    #if DEBUG
    /// The stops the walk visits, each only while the body drew it: the
    /// four buttons of each row, in the row order the queue draws them.
    private var focusStops: [FocusStop] {
        var stops: [FocusStop] = []
        for item in items {
            stops.append(.complete(item.id))
            stops.append(.carry(item.id))
            stops.append(.pin(item.id))
            stops.append(.itemEdit(item.id))
        }
        return stops
    }

    /// Each stop's report name — the very identifier its element carries,
    /// which is the string the tests' `focus` walks toward.
    private func stopIdentifier(_ stop: FocusStop) -> String {
        switch stop {
        case .complete(let id): TomIdentifiers.completeItem(itemId: id)
        case .carry(let id): TomIdentifiers.carryItem(itemId: id)
        case .pin(let id): TomIdentifiers.pinItem(itemId: id)
        case .itemEdit(let id): TomIdentifiers.editItem(itemId: id)
        }
    }

    /// Fires a stop through the same private methods the buttons and
    /// Return handlers call — the walk replaces how a stop gets focus, never
    /// what it does — re-checked against the queue as drawn, so a stale stop
    /// finds nothing and does nothing.
    private func activate(_ stop: FocusStop) {
        switch stop {
        case .complete(let id):
            guard items.contains(where: { $0.id == id }) else { return }
            complete(id)
        case .carry(let id):
            guard items.contains(where: { $0.id == id }) else { return }
            carry(id)
        case .pin(let id):
            guard items.contains(where: { $0.id == id }) else { return }
            togglePin(id)
        case .itemEdit(let id):
            guard let item = items.first(where: { $0.id == id }) else { return }
            editItem(item)
        }
    }
    #endif

    // MARK: - The actions the buttons, Return handlers, and walk all share

    private func complete(_ id: Int64) {
        do {
            try model.completeItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    private func carry(_ id: Int64) {
        do {
            try model.carryItem(id: id)
        } catch {
            model.publish("\(error)")
        }
    }

    private func togglePin(_ id: Int64) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        do {
            try model.setItemPinned(id: id, pinned: !item.pinned)
        } catch {
            model.publish("\(error)")
        }
    }

    private func editItem(_ id: Int64) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        editItem(item)
    }

    private func editItem(_ item: ActionItem) {
        itemEditTarget = ItemEditTarget(id: item.id, initialText: item.text, initialComment: item.comment ?? "")
    }

    /// Reload: the whole open queue and the name map it subtitles against —
    /// one read, one published sentence if it fails.
    private func reload() {
        do {
            items = try model.service.listOpenItems()
            var nameMap: [Int64: String] = [:]
            for person in try model.service.listPeople(includeArchived: true) {
                nameMap[person.id] = person.name
            }
            names = nameMap
        } catch {
            model.publish("\(error)")
        }
    }
}
