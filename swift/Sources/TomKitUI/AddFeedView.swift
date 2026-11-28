import SwiftUI
import TomKit

/// The Add Feed sheet: paste (or read) an ICS text and file it under a
/// label + source identity. It used to be a form drawn above the feed list
/// it serves; it is a grouped form in a sheet now, opened from the feeds
/// tab's Add Feed button or by ⌘⇧F while that tab is up. Every sentence
/// is long-standing tested prose — the field hints, the refusal "Label,
/// source and ICS text are all needed", the report "label: N inserted, M
/// updated" — and a refusal from the core publishes the core's own sentence.
///
/// The identity is the presenter's draft, passed in as bindings: a success
/// closes the sheet and clears only the ICS text (which lived here), while
/// the label, kind and source stay with the feeds screen, so the next paste
/// for the same feed edits the identity instead of retyping it — the rule
/// this form kept when it was drawn inline. A refusal leaves the sheet open
/// to fix.
///
/// The label takes real focus on open (a sheet's first frame gets the
/// grant, as the person form's name field does), and ⌘⇧F while the sheet
/// is up puts the caret back on it — the feeds screen's claim bumps
/// `feedsFocusTick`, which this sheet hears. The ICS editor is drawn with
/// its own background and border: on the old screen it was white on white
/// and could not be seen until it was typed into.
@MainActor
struct AddFeedView: View {
    private let model: AppModel
    @Binding private var label: String
    @Binding private var source: String
    @Binding private var kind: FeedSourceKind
    private let synced: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ics = ""
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the claim itself — the sheet claiming above
    /// its presenter and releasing when dismissed — lives in
    /// `FocusWalkModifier`.
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the four controls, then the sheet's
    /// Cancel and Sync.
    private enum Stop: Hashable {
        case label, kind, source, ics, cancel, sync
    }

    init(
        model: AppModel,
        label: Binding<String>,
        source: Binding<String>,
        kind: Binding<FeedSourceKind>,
        synced: @escaping () -> Void
    ) {
        self.model = model
        _label = label
        _source = source
        _kind = kind
        self.synced = synced
    }

    var body: some View {
        FormSheet(title: "Add feed") {
            Section {
                TextField("Label", text: $label, prompt: Text("e.g. Work calendar"))
                    .accessibilityIdentifier(TomIdentifiers.feedLabel)
                    .focused($focused, equals: .label)
                // `focusable` because a popup takes keyboard focus on its
                // own neither, and every walk stop must be a real focus
                // target for its activation's focus write to land.
                Picker("Kind", selection: $kind) {
                    Text("URL").tag(FeedSourceKind.url)
                    Text("File").tag(FeedSourceKind.file)
                }
                .accessibilityIdentifier(TomIdentifiers.feedKind)
                .focusable()
                .focused($focused, equals: .kind)
                TextField(
                    "Source",
                    text: $source,
                    prompt: Text("Feed URL or .ics path — the identity it is filed under")
                )
                .accessibilityIdentifier(TomIdentifiers.feedSource)
                .focused($focused, equals: .source)
            }
            Section("ICS contents") {
                TextEditor(text: $ics)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 160)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.separator)
                    )
                    .accessibilityIdentifier(TomIdentifiers.feedIcs)
                    .focused($focused, equals: .ics)
            }
        } hidden: {
            #if DEBUG
            // The feeds screen gates its own report while this sheet is up,
            // so only one report is ever visible.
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
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sync feed") {
                    sync()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.sync)
                .focused($focused, equals: .sync)
            }
        }
        .onAppear {
            focused = .label
        }
        .onChange(of: model.feedsFocusTick) { _, _ in
            focused = .label
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.settings, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// Sync: all three fields trimmed and required (the ICS only for
    /// blankness — the text itself goes to the parser as pasted), the core's
    /// pure import path (`syncFeed` with no etag), then the long-standing
    /// order: re-read the presenter, close, and report the counts. A throw
    /// publishes the core's own sentence — the whole `err` envelope text,
    /// the wire's user-facing authority — and keeps the sheet open.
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
            synced()
            dismiss()
            model.publish(
                "\(trimmedLabel): \(outcome.report.inserted) inserted, \(outcome.report.updated) updated"
            )
        } catch {
            // A throw here is a problem, not an ordinary sentence.
            model.publishProblem("\(error)")
        }
    }

    #if DEBUG
    /// The six stops, in body order; static and never empty.
    private static let walkStops: [Stop] = [.label, .kind, .source, .ics, .cancel, .sync]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .label: TomIdentifiers.feedLabel
        case .kind: TomIdentifiers.feedKind
        case .source: TomIdentifiers.feedSource
        case .ics: TomIdentifiers.feedIcs
        case .cancel: "cancel"
        case .sync: TomIdentifiers.sync
        }
    }

    /// The stop's real action: controls take the caret, Cancel closes, and
    /// Sync syncs what the sheet holds.
    private func activate(_ stop: Stop) {
        switch stop {
        case .label: focused = .label
        case .kind: focused = .kind
        case .source: focused = .source
        case .ics: focused = .ics
        case .cancel: dismiss()
        case .sync: sync()
        }
    }
    #endif
}
