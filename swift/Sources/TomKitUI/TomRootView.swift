import AppKit
import SwiftUI
import TomKit

/// The shell: a sidebar of destinations over a detail that shows the selected
/// one, per the spec's Navigation section — Due / People / Feeds, Search below
/// the divider. Selection lives in `AppModel.selection`, not in a navigation
/// stack: a row click *selects*, and the commands deep-link by setting the
/// same property (which is why `View → Calendar Feeds…` moves this detail
/// without any row being touched).
///
/// The first beat has no selection — `AppModel`'s doc calls nil the honest
/// answer — and the detail shows the due queue anyway, because the old app's home
/// screen was that queue. The window's minimum content size moved here from
/// the placeholder it replaced.
@MainActor
public struct TomRootView: View {
    @Bindable private var model: AppModel

    public init(model: AppModel) {
        self._model = Bindable(model)
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section {
                    row(.due, title: "Due", icon: "list.bullet.clipboard",
                        identifier: TomIdentifiers.sectionDue)
                    row(.people, title: "People", icon: "person.2",
                        identifier: TomIdentifiers.sectionPeople)
                    row(.feeds, title: "Feeds", icon: "cloud",
                        identifier: TomIdentifiers.sectionFeeds)
                }
                Section {
                    row(.search, title: "Search", icon: "magnifyingglass",
                        identifier: TomIdentifiers.sectionSearch)
                }
            }
            // The brief asked for a 180-point floor; this SDK's modifier
            // demands an ideal alongside it, so the rail opens at a normal
            // macOS sidebar width and may still shrink to 180.
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            switch model.selection {
            case nil, .due: DueView(model: model)
            case .people: PeopleView(model: model)
            case .feeds: FeedsView(model: model)
            case .search: SearchView(model: model)
            }
        }
        .frame(minWidth: 720, minHeight: 560)
        // The shell's own toolbar holds Export — the old app put it in the home
        // screen's actions, and the native shell is where a macOS window
        // puts a command that belongs to the whole database rather than to
        // whichever screen is up. The button and the menu/⌘E route run the
        // same function (ruling: one flow, two doors), so the tooltip is
        // the command's own words, not a new sentence.
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    Self.runExportBackup(model: model)
                } label: {
                    Label("Export Backup", systemImage: "square.and.arrow.up")
                }
                .help(TomCommand.exportBackup.tooltip)
                .accessibilityIdentifier(TomIdentifiers.export)
            }
        }
        // Reported sentences float over whichever screen is showing, the way
        // The old app's snack bars did — the shell hosts them because every screen
        // publishes into the one queue (a feed sync from the feeds screen and
        // an archive from People are the same kind of fact).
        .overlay(alignment: .top) {
            ReportBanners(model: model)
        }
        // The shell hosts the person form — the one sheet ⌘N and any
        // on-screen add button share, because `presentPersonForm` sets the
        // flag the command and the sheet both agree on. The archive-confirm
        // sheet is PeopleView's own, per the ledger's Task 10 ruling.
        .sheet(isPresented: $model.personFormPresented) {
            PersonFormView(model: model)
        }
        // The restore/undo confirmation — the shell hosts it exactly like the
        // person form (one sheet, two doors: the floor claim behind ⌘O and
        // the due screen's undo card), and it is `item:` rather than
        // `isPresented:` because what the sheet says *is* its payload (see
        // `restorePrompt`'s comment).
        .sheet(item: $model.restorePrompt) { prompt in
            RestoreConfirmView(model: model, prompt: prompt)
        }
    }

    private func row(
        _ section: TomSection, title: String, icon: String, identifier: String
    ) -> some View {
        Label(title, systemImage: icon)
            .tag(section)
            .accessibilityIdentifier(identifier)
    }

    /// The export flow, called from both doors: the toolbar button here and
    /// the floor claim behind the menu and ⌘E in the app entry point
    /// (ruling: one function, so the two can never disagree about what
    /// Export does). The old app waited on a platform channel to show a panel for
    /// it; the native shell owns its panel outright — `NSSavePanel` run
    /// modally on the main actor, which is what macOS apps have always done
    /// with save panels. The panel proposes the stamped name; whatever the
    /// user chooses wins over it, and the success sentence names the chosen
    /// path exactly as the old app's did. A cancel is a plain report, not a
    /// problem: nothing went wrong.
    public static func runExportBackup(model: AppModel) {
        let json: String
        do {
            json = try model.service.exportJson()
        } catch {
            model.publishProblem("\(error)")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exportSuggestedName()
        #if DEBUG
        // A launched test may aim the panel at its own scratch directory: the
        // panel service's per-bundle-id directory memory survives across
        // launches and tests, so without this a test would find its panel
        // looking wherever the last committed save left it (the ledger's
        // Task 17 ruling; `TestHooks.panelDirectory`'s witness). A release
        // build has no seam to honour — AppKit's own memory stands.
        panel.directoryURL = TestHooks.panelDirectory.map { URL(fileURLWithPath: $0) }
        #endif
        guard panel.runModal() == .OK, let url = panel.url else {
            model.publish("Export cancelled")
            return
        }
        do {
            try json.write(to: url, atomically: true, encoding: .utf8)
            model.publish("Exported to \(url.path)")
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// The restore flow, called from the floor claim behind File → Restore
    /// from Backup… / ⌘O. A plain open panel run modally, the sibling of
    /// export's save panel: the same user-selected read-write grant that lets
    /// the app write where the user pointed is what lets it read there. The old app
    /// sequenced the file ahead of the question (`_restoreFrom`: read,
    /// `checkRestoreJson`, `currentCounts`, and the dialog last), so a file
    /// that is not a backup refuses with Rust's one sentence and shows no
    /// dialog — Review Focus 1: nothing written anywhere. A dismissed panel
    /// is a plain report, export's rule for the same reason: nothing went
    /// wrong, the user changed their mind.
    public static func runRestoreBackup(model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        #if DEBUG
        // The open panel's twin of the save panel's seam above: an open panel
        // inherits the directory the last *save* committed (green2's dumps
        // watched a restore test's panel open on another test's save
        // directory), so a launched test names where its file actually
        // stands. Release builds keep AppKit's memory untouched.
        panel.directoryURL = TestHooks.panelDirectory.map { URL(fileURLWithPath: $0) }
        // And the file itself, when the launch names one: plain keystrokes
        // reach this panel only sometimes and its rows deny hit-targeting,
        // so selection cannot be driven by hand — TomKit's
        // `TestHooks.panelFile` tells the full witness. The mechanism is
        // `directoryURL` handed the *file*: a panel run on this machine
        // reported its `url` standing on the file from its first moment
        // while the parent-only control reported nil — AppKit navigates to
        // the parent and stands on the file, public API alone. The two
        // doors that look natural are both locked: `setURL:` throws as
        // internal API, and `URLs` is not KVC-compliant. The panel opens
        // *on* the file, and the test still presses the real Open button
        // and this function really reads whatever the panel hands back;
        // only the finger-selection is a launch fact. An AppKit that
        // ignored this would leave Open disabled, which is the gate the
        // test fails on.
        if let file = TestHooks.panelFile {
            panel.directoryURL = URL(fileURLWithPath: file)
        }
        #endif
        guard panel.runModal() == .OK, let url = panel.url else {
            model.publish("Restore cancelled")
            return
        }
        promptRestore(model, undo: false, source: url)
    }

    /// The undo door: the app's own copy beside the database, offered by the
    /// due card and the "Undo Last Restore" menu. The old app's guard before the
    /// dialog was one question (`restoreLastBackup`: the card was drawn from
    /// a stat and the file can be gone by the time it is tapped), so a
    /// missing copy says so plainly, re-reads availability — the card goes
    /// and the menu greys from the same read — and never opens a dialog.
    /// What *is* there is read and checked exactly as an outside file is:
    /// undo is an ordinary restore, and that is what buys it its own undo.
    public static func runUndoRestore(model: AppModel) {
        let path: String?
        do {
            path = try model.service.restoreBackupPath()
        } catch {
            model.publishProblem("\(error)")
            return
        }
        guard let path, FileManager.default.fileExists(atPath: path) else {
            model.publish("That copy is no longer there — nothing to undo")
            model.refreshUndoAvailability()
            model.noteDataChanged()
            return
        }
        promptRestore(model, undo: true, source: URL(fileURLWithPath: path))
    }

    /// What both restore doors share, up to the dialog: read the file, ask
    /// the core what it holds with nothing written (`checkRestoreJson`), and
    /// read what is live to set beside it. A throw at any step is a published
    /// refusal and no prompt — the two-call rule leaves the dialog's own
    /// confirm as the only writer in the whole flow.
    private static func promptRestore(_ model: AppModel, undo: Bool, source: URL) {
        let text: String
        do {
            text = try String(contentsOf: source, encoding: .utf8)
        } catch {
            model.publishProblem("\(error)")
            return
        }
        let preview: RestorePreview
        do {
            preview = try model.service.checkRestoreJson(text: text)
        } catch {
            model.publishProblem("\(error)")
            return
        }
        let live: TableCounts
        do {
            live = try model.service.currentCounts()
        } catch {
            model.publishProblem("\(error)")
            return
        }
        model.restorePrompt = RestorePrompt(preview: preview, live: live, undo: undo, text: text)
    }
}
