import SwiftUI
import TomKit

/// The restore/undo confirmation — the old restore dialog's `_restoreDialog`
/// word for word: the file's stamp, its counts set against the live
/// database's, and the three warnings, one title and stamp sentence apart
/// between the restore and the undo. `undo` changes the words and not the
/// mechanics (the old app's own comment says it): the app's safety copy is a backup
/// like any other, so the undo dialog carries all three warnings too — the
/// second one is true *because* an undo is itself undoable — and its
/// confirm button is "Replace everything" there as well.
///
/// It opens with focus on Cancel and Escape is Cancel's, and its confirm is
/// the only thing that writes: the presenter already read and checked the
/// file (nothing this sheet shows could fail for being malformed — the
/// malformed file never reached here), so its only failure surface is the
/// write itself, and the old app threw past the dialog into a `showError` with
/// the database untouched.
@MainActor
struct RestoreConfirmView: View {
    private let model: AppModel
    private let prompt: RestorePrompt

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedStop: FocusedStop?
    #if DEBUG
    /// The walk protocol exactly as the archive sheet's (`ArchiveConfirmView`
    /// tells why plain `@State` and not `@FocusState` carries the walk): the
    /// sheet claims above its presenter, answers the topmost owner's hop,
    /// and hands back when dismissed.
    @State private var focusToken: UUID?
    @State private var walkedStop: FocusedStop?
    #endif

    private enum FocusedStop: Hashable {
        case cancel, confirm
    }

    init(model: AppModel, prompt: RestorePrompt) {
        self.model = model
        self.prompt = prompt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(prompt.undo ? "Undo the last restore?" : "Restore this backup?")
                .font(.headline)
            // The old app drew this line in blueGrey — the calm tint, neither an
            // error nor a warning; the ordinary secondary label is this
            // app's idiom for that (the due screen's severity comment).
            Text(prompt.undo
                ? "Saved \(backupStamp(prompt.preview.exportedAt)), just before that restore."
                : "Taken \(backupStamp(prompt.preview.exportedAt)).")
                .foregroundStyle(.secondary)
            // The dialog's own identifier, on an invisible leaf of its own —
            // the focus-report shape, because ids worn by content containers
            // hide their children on this machine (the Task 14 ruling, and
            // this dialog's whole point is that tests read its cells). The
            // leaf carries its id word as text so it is never empty enough
            // for AX to prune, and no sentence any test asserts-on contains
            // it.
            Text("restore-dialog")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.restoreDialog)
            // The two columns the user is comparing, in table order and in
            // the bold header the old app used, its number columns right-aligned.
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("")
                        .fontWeight(.bold)
                    Text("Backup")
                        .fontWeight(.bold)
                        .gridColumnAlignment(.trailing)
                    Text("This database")
                        .fontWeight(.bold)
                        .gridColumnAlignment(.trailing)
                }
                countRow("people", prompt.preview.counts.people, prompt.live.people)
                countRow("meetings", prompt.preview.counts.meetings, prompt.live.meetings)
                countRow("action items", prompt.preview.counts.actionItems, prompt.live.actionItems)
                countRow("calendar feeds", prompt.preview.counts.calendarFeeds, prompt.live.calendarFeeds)
                countRow("calendar events", prompt.preview.counts.calendarEvents, prompt.live.calendarEvents)
            }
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
            #if DEBUG
            // The sheet's report line while it owns the walk — same shape and
            // same clear-foreground invisibility as its presenter's.
            Text("FOCUS \(walkedStop.map { stopIdentifier($0) } ?? "none")")
                .foregroundStyle(.clear)
                .accessibilityIdentifier(TomIdentifiers.focusReport)
            #endif
            HStack {
                Button("Cancel") {
                    cancel()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focusedStop, equals: .cancel)
                Spacer()
                Button("Replace everything") {
                    confirm()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(TomIdentifiers.restoreConfirm)
                .focused($focusedStop, equals: .confirm)
                .onKeyPress(.return) {
                    confirm()
                    return .handled
                }
            }
        }
        .padding()
        // The old app's dialog content was 380 wide; the archive sheet's idiom of
        // a fixed frame applies here at that width.
        .frame(width: 380)
        .onAppear {
            focusedStop = .cancel
            #if DEBUG
            walkedStop = .cancel
            focusToken = model.claimTestFocus()
            #endif
        }
        .onDisappear {
            #if DEBUG
            if let focusToken { model.releaseTestFocus(focusToken) }
            focusToken = nil
            #endif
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

    /// One table row: the label, and the two counts the user is comparing —
    /// bare numbers, as the old app's `'${row.$2}'` printed them.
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
    /// One hop between the sheet's two buttons, in the order the body
    /// declares them — the archive sheet's walk at the same two stops.
    private func advanceWalk() {
        let stops: [FocusedStop] = [.cancel, .confirm]
        let index = walkedStop.flatMap { stops.firstIndex(of: $0) } ?? -1
        walkedStop = stops[(index + 1) % stops.count]
    }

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
    private func activateWalked() {
        switch walkedStop {
        case .cancel: cancel()
        case .confirm: confirm()
        case nil: break
        }
    }
    #endif

    /// Backing out is an answer too: the old app's `cancelled` outcome snacked —
    /// restore and undo name it differently because what was abandoned
    /// differs, "Restore cancelled" for a file never applied and "Undo
    /// cancelled" for the way back declined.
    private func cancel() {
        dismiss()
        model.publish(prompt.undo ? "Undo cancelled" : "Restore cancelled")
    }

    /// Live's order, the archive sheet's shape: the dialog has already gone
    /// (its dismiss was its pop), and only then the write — a throw lands as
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
