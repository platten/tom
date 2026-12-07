import SwiftUI
import TomKit

/// The restore/undo confirmation — its sentences carried verbatim: the
/// file's stamp, its counts set against the live
/// database's, and the three warnings, one title and stamp sentence apart
/// between the restore and the undo. `undo` changes the words and not the
/// mechanics: the app's safety copy is a backup
/// like any other, so the undo dialog carries all three warnings too — the
/// second one is true *because* an undo is itself undoable — and its
/// confirm button is "Replace everything" there as well.
///
/// It opens with focus on Cancel and Escape is Cancel's, and its confirm is
/// the only thing that writes: the presenter already read and checked the
/// file (nothing this sheet shows could fail for being malformed — the
/// malformed file never reached here), so its only failure surface is the
/// write itself — and a throw must land as one published sentence with
/// the database untouched.
@MainActor
struct RestoreConfirmView: View {
    private let model: AppModel
    private let prompt: RestorePrompt

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedStop: FocusedStop?
    #if DEBUG
    /// Where the walk stands, exactly as the archive sheet's
    /// (`ArchiveConfirmView` tells why plain `@State` and not `@FocusState`
    /// carries the walk); the claim itself — the sheet claiming above its
    /// presenter, releasing when dismissed, the tick answers for the topmost
    /// owner — lives in `FocusWalkModifier`.
    @State private var walkedStop: FocusedStop?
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

    private enum FocusedStop: Hashable {
        case cancel, confirm
    }

    init(model: AppModel, prompt: RestorePrompt) {
        self.model = model
        self.prompt = prompt
    }

    var body: some View {
        // The stamp line is the alert's calm message — neither an error nor
        // a warning; the ordinary secondary label is this app's idiom for
        // that (the due screen's severity comment).
        ConfirmSheet(
            systemImage: prompt.undo
                ? "arrow.uturn.backward.circle.fill"
                : "externaldrive.fill.badge.exclamationmark",
            title: prompt.undo ? "Undo the last restore?" : "Restore this backup?",
            message: prompt.undo
                ? "Saved \(backupStamp(prompt.preview.exportedAt)), just before that restore."
                : "Taken \(backupStamp(prompt.preview.exportedAt))."
        ) {
            // The two columns the user is comparing, in table order under a
            // bold header, the number columns right-aligned, on one card.
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("")
                        .fontWeight(.semibold)
                    Text("Backup")
                        .fontWeight(.semibold)
                        .gridColumnAlignment(.trailing)
                    Text("This database")
                        .fontWeight(.semibold)
                        .gridColumnAlignment(.trailing)
                }
                Divider()
                    .gridCellUnsizedAxes(.horizontal)
                countRow("people", prompt.preview.counts.people, prompt.live.people)
                countRow("meetings", prompt.preview.counts.meetings, prompt.live.meetings)
                countRow("action items", prompt.preview.counts.actionItems, prompt.live.actionItems)
                countRow("calendar feeds", prompt.preview.counts.calendarFeeds, prompt.live.calendarFeeds)
                countRow("calendar events", prompt.preview.counts.calendarEvents, prompt.live.calendarEvents)
            }
            .monospacedDigit()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: tomCardShape)
            .overlay(tomCardShape.strokeBorder(.separator.opacity(0.5)))
            VStack(alignment: .leading, spacing: 8) {
                Text("Restoring replaces every row. A person, meeting, item or feed the file does not mention is deleted.")
                // True in both modes, because the copy is written by every
                // restore including this one — so an undo is as undoable as
                // the restore it undoes. The limit is honest too: one deep,
                // and the next restore overwrites it.
                Text("What is here now is written to a copy beside your database first, so this can be undone from home — once, until the next restore replaces that copy.")
                Text("Export your own copy if you want one that will not be replaced.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        } hidden: {
            // The dialog's own identifier, on an invisible leaf of its own —
            // the focus-report shape, because ids worn by content containers
            // hide their children on this machine, and this dialog's whole
            // point is that tests read its cells. The leaf carries its id
            // word as text so it is never empty enough for AX to prune, and
            // no sentence any test asserts-on contains it.
            VStack {
                Text("restore-dialog")
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.restoreDialog)
                #if DEBUG
                // The sheet's report line while it owns the walk — same
                // shape and same clear-foreground invisibility as its
                // presenter's.
                if isWalkOwner {
                    Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(TomIdentifiers.focusReport)
                }
                #endif
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    cancel()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focusedStop, equals: .cancel)
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("Replace everything", role: .destructive) {
                    confirm()
                }
                .accessibilityIdentifier(TomIdentifiers.restoreConfirm)
                .focused($focusedStop, equals: .confirm)
                .onKeyPress(.return) {
                    confirm()
                    return .handled
                }
            }
        }
        .onAppear {
            focusedStop = .cancel
        }
        #if DEBUG
        // The walk parks on the sheet's first declared stop — the logical
        // twin of the real Cancel focus the line above asks AppKit for.
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// One table row: the label, and the two counts the user is comparing —
    /// bare numbers, nothing decorated.
    private func countRow(_ label: String, _ backup: Int64, _ live: Int64) -> some View {
        GridRow {
            Text(label)
            Text("\(backup)")
                .gridColumnAlignment(.trailing)
            Text("\(live)")
                .gridColumnAlignment(.trailing)
        }
    }

    #if DEBUG
    /// The two stops, in the order the body declares them — the archive
    /// sheet's walk at the same two stops — static and never empty.
    private static let walkStops: [FocusedStop] = [.cancel, .confirm]

    /// The report name of each stop — confirm answers as its own identifier
    /// (`restore-confirm`, what a test walks toward), Cancel under the word a
    /// reader would say, exactly as the archive sheet names its two.
    private func stopIdentifier(_ stop: FocusedStop) -> String {
        switch stop {
        case .cancel: "cancel"
        case .confirm: TomIdentifiers.restoreConfirm
        }
    }

    /// Fires the walked stop — Cancel's button publishes its own sentence,
    /// Confirm runs the sheet's own `confirm`, the same calls its button and
    /// its Return handler make.
    private func activate(_ stop: FocusedStop) {
        switch stop {
        case .cancel: cancel()
        case .confirm: confirm()
        }
    }
    #endif

    /// Backing out is an answer too, and gets reported —
    /// restore and undo name it differently because what was abandoned
    /// differs, "Restore cancelled" for a file never applied and "Undo
    /// cancelled" for the way back declined.
    private func cancel() {
        dismiss()
        model.publish(prompt.undo ? "Undo cancelled" : "Restore cancelled")
    }

    /// The archive sheet's order: the dialog has already gone
    /// (dismiss first), and only then the write — a throw lands as
    /// one published sentence with nothing refreshed, because the database
    /// stayed exactly as it was, while the success says the counts the
    /// confirmation just promised and where the replaced state went.
    /// Availability and the revision bump ride the success only, and
    /// directly: the menu's grey-out must track even when the due screen is
    /// not the visible one that would reload and re-read for itself.
    private func confirm() {
        dismiss()
        let report: RestoreReport
        do {
            report = try model.service.restoreJson(text: prompt.text)
        } catch {
            model.publishProblem("\(error)")
            return
        }
        model.publish(restoredLine(
            what: prompt.undo ? "Undid the last restore" : "Restored",
            counts: report.counts,
            backupPath: report.backupPath
        ))
        model.noteDataChanged()
        model.refreshUndoAvailability()
    }
}
