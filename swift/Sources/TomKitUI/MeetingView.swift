import SwiftUI
import TomKit

/// The meeting viewer, a sheet over the detail: where a past 1:1 is *read*.
/// A meeting row's body opens this; the pencil and the context menu's
/// "Edit meeting" keep opening the editor directly. Same data discipline as
/// both editors — presented with `MeetingEditTarget` (id + the name its
/// title needs, never a pre-fetched meeting), it re-reads the meeting on
/// appear through `getMeeting(id)`, fills typed state, and carries the same
/// publish-and-close failure line.
///
/// The body: the summary as a heading over the subtitle line
/// (`ymdHm · 30 min · channel`, the row's own wording), then the four note
/// sections in the record screen's order and titles, each rendered as
/// markdown — empty sections hide, and a meeting with no notes at all says
/// "No notes recorded." rather than drawing four empty headings.
///
/// Toolbar: **Edit** (primary) dismisses the viewer and then presents the
/// editor for the same meeting — one sheet at a time, the app's existing
/// feel — **Prepare Recap** (gated on one non-blank note field; the door's
/// three fields, Other Notes excluded) does the same hand-off to the recap
/// sheet, and **Done** cancels. No delete: deletion stays in the editor.
///
/// Debug walk: stops `[edit, recap, done]`, parked on Edit, same claim
/// protocol — the report names are the element identifiers.
@MainActor
struct MeetingView: View {
    private let target: MeetingEditTarget
    private let model: AppModel
    /// Fires the viewer's Edit door: dismiss here, present the editor there.
    private let onEdit: @MainActor () -> Void
    /// Fires the viewer's Prepare Recap door: dismiss here, present the
    /// recap sheet there — the Edit handoff's exact move.
    private let onRecap: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var meeting: Meeting?
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the claim itself — park, release, tick answers —
    /// lives in `FocusWalkModifier`.
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the toolbar's Edit, then Prepare
    /// Recap, then Done.
    private enum Stop: Hashable {
        case edit, recap, done
    }

    init(
        target: MeetingEditTarget,
        model: AppModel,
        onEdit: @escaping @MainActor () -> Void,
        onRecap: @escaping @MainActor () -> Void
    ) {
        self.target = target
        self.model = model
        self.onEdit = onEdit
        self.onRecap = onRecap
    }

    /// The door's gate: at least one of the three note fields must carry a
    /// non-blank value — a meeting whose only words are Other Notes gets no
    /// recap, because the recap is built from these three fields and nothing
    /// else. Blank means whitespace-only too.
    static func recapEnabled(roses: String, thorns: String, helpNeeded: String) -> Bool {
        ![roses, thorns, helpNeeded].allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The gate over the loaded meeting — the button's `.disabled` and the
    /// debug walk's activation share this one predicate. The walk dispatches
    /// a stop without checking availability (`FocusWalkModifier` fires
    /// `activate` on its tick), so a closed door must be guarded there too:
    /// otherwise the walk would open the recap for an Other Notes-only
    /// meeting, or one still loading.
    private var recapDoorOpen: Bool {
        Self.recapEnabled(
            roses: meeting?.rosesMd ?? "",
            thorns: meeting?.thornsMd ?? "",
            helpNeeded: meeting?.helpNeededMd ?? ""
        )
    }

    var body: some View {
        FormSheet(title: "1:1 with \(target.personName)") {
            if let meeting {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meeting.summary)
                            .font(.title2.weight(.semibold))
                        Text(meetingSubtitle(meeting))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The section titles are `SectionHeader` text rather than
                // `Section(…)` form headers: a heading-traited form header
                // vends no accessibility value on macOS (TomStyle's recorded
                // finding), and the flow test reads these titles by value.
                if !meeting.rosesMd.isEmpty {
                    Section {
                        SectionHeader("Roses (wins, things going well)")
                        MarkdownText(meeting.rosesMd)
                    }
                }
                if !meeting.thornsMd.isEmpty {
                    Section {
                        SectionHeader("Thorns (challenges, frustrations, blockers)")
                        MarkdownText(meeting.thornsMd)
                    }
                }
                if !meeting.helpNeededMd.isEmpty {
                    Section {
                        SectionHeader("Help Needed (support requested)")
                        MarkdownText(meeting.helpNeededMd)
                    }
                }
                if !meeting.otherNotesMd.isEmpty {
                    Section {
                        SectionHeader("Other Notes")
                        MarkdownText(meeting.otherNotesMd)
                    }
                }
                if meeting.rosesMd.isEmpty && meeting.thornsMd.isEmpty
                    && meeting.helpNeededMd.isEmpty && meeting.otherNotesMd.isEmpty {
                    Section {
                        Text("No notes recorded.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } hidden: {
            #if DEBUG
            // Nothing stacks above this sheet — the editor is presented only
            // after the viewer has gone — so its report is simply on while it
            // is open, and the detail's gate gained `meetingViewTarget == nil`
            // for exactly that.
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                Button("Edit") {
                    edit()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.meetingViewEdit)
                .focused($focused, equals: .edit)
                Button("Prepare Recap") {
                    prepareRecap()
                }
                .disabled(!recapDoorOpen)
                .accessibilityIdentifier(TomIdentifiers.meetingViewRecap)
                .focused($focused, equals: .recap)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(TomIdentifiers.meetingViewDone)
                .focused($focused, equals: .done)
            }
        }
        .onAppear {
            // Real focus for the typing channels parks on the primary door;
            // the walk's park on its first declared stop and its claim follow
            // beside them, through `FocusWalkModifier` on this chain, like
            // every sheet here.
            focused = .edit
            load()
        }
        #if DEBUG
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    #if DEBUG
    /// The three stops, static and never empty — parked on Edit, the sheet's
    /// primary.
    private static let walkStops: [Stop] = [.edit, .recap, .done]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .edit: TomIdentifiers.meetingViewEdit
        case .recap: TomIdentifiers.meetingViewRecap
        case .done: TomIdentifiers.meetingViewDone
        }
    }

    private func activate(_ stop: Stop) {
        switch stop {
        case .edit: edit()
        case .recap:
            // The walk dispatches without checking availability, so a closed
            // door stays closed here: the viewer stays open.
            guard recapDoorOpen else { return }
            prepareRecap()
        case .done: dismiss()
        }
    }
    #endif

    /// The sheet reads the meeting's fields on appear rather than being
    /// handed them; a meeting that cannot be read closes the sheet under one
    /// published sentence — the editors' precedent for a failed load.
    private func load() {
        do {
            meeting = try model.service.getMeeting(id: target.id)
        } catch {
            model.publish("\(error)")
            dismiss()
        }
    }

    /// Edit from the viewer: the viewer goes first, the editor is presented
    /// after — one sheet at a time. The target is remembered *before* the
    /// dismissal starts, so the viewer's `onDismiss` always finds it.
    private func edit() {
        onEdit()
        dismiss()
    }

    /// Prepare Recap from the viewer: the same dismiss-then-present handoff
    /// as Edit — the viewer goes first, the recap sheet is presented after,
    /// one sheet at a time. The target is remembered *before* the dismissal
    /// starts, so the viewer's `onDismiss` always finds it.
    private func prepareRecap() {
        onRecap()
        dismiss()
    }

    /// The row's subtitle wording, verbatim: `ymdHm · 30 min · channel`,
    /// each part only when the meeting carries it — the file-scope line in
    /// `PersonDetailView.swift`, so the viewer's header renders the very
    /// same sentence.
    private func meetingSubtitle(_ meeting: Meeting) -> String {
        meetingSubtitleLine(meeting)
    }
}