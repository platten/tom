import AppKit
import SwiftUI
import TomKit

/// The shell: a sidebar of destinations over a detail that shows the selected
/// one — Due / Calendar / People — and a search field in the window
/// toolbar, always there. The feeds screen is not one of these destinations:
/// it lives in the Settings window's Feeds tab (the View menu's
/// "Calendar Feeds…" opens that window there, and the shell only hears the
/// tick). Selection lives in `AppModel.selection`, not in a navigation
/// stack: a row click *selects*, and the commands deep-link by setting the
/// same property.
///
/// The first beat has no selection — `AppModel`'s doc calls nil the honest
/// answer — and the detail shows the due queue anyway: it is the screen that
/// greets a fresh launch. The window's minimum content size lives here, on
/// the view that owns the window's content.
@MainActor
public struct TomRootView: View {
    @Bindable private var model: AppModel
    /// The toolbar search field's focus. Written on appear when the launch
    /// opens on search, and on every `searchFocusTick` — ⌘F from anywhere.
    /// Unlike a detail's fields, the toolbar field takes these writes after
    /// a programmatic navigation too (the Batch 0 spike witnessed both).
    @FocusState private var searchFocused: Bool
    /// The door that opens the Settings window. Only the shell can reach it
    /// — the floor claim runs in the app entry point, outside any view — so
    /// the claim's `settingsOpenTick` rides this onChange, the same shape as
    /// `searchFocusTick`.
    @Environment(\.openSettings) private var openSettings

    public init(model: AppModel) {
        self._model = Bindable(model)
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section {
                    row(.due, title: "Due", icon: "list.bullet.clipboard",
                        identifier: TomIdentifiers.sectionDue)
                    row(.items, title: "Items", icon: "checklist",
                        identifier: TomIdentifiers.sectionItems)
                    row(.calendar, title: "Calendar", icon: "calendar",
                        identifier: TomIdentifiers.sectionCalendar)
                    row(.people, title: "People", icon: "person.2",
                        identifier: TomIdentifiers.sectionPeople)
                }
            }
            // The rail keeps its 180-point floor; this SDK's modifier
            // demands an ideal alongside it, so it opens at a normal
            // macOS sidebar width and may still shrink to 180.
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            switch model.selection {
            case nil, .due: DueView(model: model)
            case .items: ItemsView(model: model)
            case .people: PeopleView(model: model)
            case .calendar: CalendarView(model: model)
            case .search: SearchView(model: model)
            }
        }
        .frame(minWidth: 720, minHeight: 560)
        // Search is the window's, not a screen's: the field sits in the
        // toolbar on every screen, and typing into it shows the results in
        // the detail (`TomSection.search`, a destination with no sidebar row
        // of its own). Clearing the field leaves the results screen on its
        // "Type to search…" line rather than jumping away mid-retype; a
        // sidebar row is the way out. The query lives on the model, so the
        // search runs here, on every keystroke, whichever screen is up.
        .searchable(
            text: $model.searchQuery,
            placement: .toolbar,
            prompt: Text("Search people, meetings, items")
        )
        .searchFocused($searchFocused)
        .onChange(of: model.searchQuery) { _, query in
            model.runSearch()
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               model.selection != .search
            {
                model.selection = .search
            }
        }
        .onChange(of: model.searchFocusTick) { _, _ in
            searchFocused = true
        }
        // The feeds doors' one request: the floor claim behind ⌘⇧F and the
        // feed-problem card both set the Feeds tab on the model and bump
        // this tick. Two observers answer it — this one (the main window's
        // body, when mounted) and the shell's status-item label (always
        // mounted, so the door answers from menu-bar residency too); the
        // double openSettings is idempotent — the second call fronts the
        // already-open window. The tab is already set, so the window opens
        // at the Feeds tab.
        .onChange(of: model.settingsOpenTick) { _, _ in
            openSettings()
        }
        .onAppear {
            if model.selection == .search {
                searchFocused = true
            }
        }
        // The shell's own toolbar holds the two export doors: each belongs
        // to the whole database rather than to whichever screen is up, and
        // the shell is where a macOS window puts such a command. Each button
        // and its menu/chord route run the same function (one flow, two
        // doors), so the tooltip is the command's own words, not a new
        // sentence.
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
            ToolbarItem(placement: .automatic) {
                Button {
                    Self.runExportMeetingsXlsx(model: model)
                } label: {
                    Label("Export 1:1s", systemImage: "tablecells")
                }
                .help(TomCommand.exportMeetings.tooltip)
                .accessibilityIdentifier(TomIdentifiers.exportMeetings)
            }
        }
        // Reported sentences float over whichever screen is showing — the
        // shell hosts them because every screen publishes into the one queue
        // (a feed sync from the feeds screen and an archive from People are
        // the same kind of fact).
        .overlay(alignment: .top) {
            ReportBanners(model: model)
        }
        // The shell hosts the person form — the one sheet ⌘N and any
        // on-screen add button share, because `presentPersonForm` sets the
        // flag the command and the sheet both agree on. The archive-confirm
        // sheet is PeopleView's own.
        .sheet(isPresented: $model.personFormPresented) {
            PersonFormView(model: model)
        }
        // The export sheet — the Excel export's optional date range, the one
        // flag both doors agree on. Its Export button runs the flow below;
        // Cancel dismisses without attempting anything.
        .sheet(isPresented: $model.exportSheetPresented) {
            ExportMeetingsSheet(model: model)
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
    /// (one function, so the two can never disagree about what Export
    /// does). The shell owns its panel outright — `NSSavePanel` run modally
    /// on the main actor, which is what macOS apps have always done with
    /// save panels. The panel proposes the stamped name; whatever the user
    /// chooses wins over it, and the success sentence names the chosen path
    /// verbatim. A cancel is a plain report, not a problem: nothing went
    /// wrong.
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
        // looking wherever the last committed save left it (the witness
        // behind `TestHooks.panelDirectory`). A release build has no seam to
        // honour — AppKit's own memory stands.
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

    /// The Excel export's door: the toolbar button here and the floor claim
    /// behind the menu and ⌘⇧E in the app entry point both call this, and
    /// it sets the one flag both doors and the sheet agree on — the sheet
    /// owns the range choice, and its Export button runs the flow below
    /// (one flow, two doors, the way the backup's is).
    public static func runExportMeetingsXlsx(model: AppModel) {
        model.exportSheetPresented = true
    }

    /// The Excel export flow, the mirror of `runExportBackup` for the
    /// workbook door: called by the sheet's Export button once the sheet is
    /// gone. `from`/`to` are the sheet's optional range — nil while the
    /// switch is off, which is everything, as before. Three differences from
    /// the backup's flow, the rest the same sentences and the same panel
    /// rules — the call hands back the file's *bytes* (the core built the
    /// workbook; the timezone is the machine's own, because the core stores
    /// UTC and has no local zone of its own), the panel proposes the
    /// workbook's stamped name, and the write is a `Data` write. No 1:1s
    /// saved, or a range that matches nothing: the core's refusal is a
    /// published problem, and the panel never opens.
    public static func runExportMeetingsXlsx(
        model: AppModel, from: CalendarDay?, to: CalendarDay?
    ) {
        let data: Data
        do {
            data = try model.service.exportMeetingsXlsx(
                timezone: TimeZone.current.identifier, from: from, to: to
            )
        } catch {
            model.publishProblem("\(error)")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = meetingsExportSuggestedName()
        #if DEBUG
        // The save panel's twin of the backup panel's seam above: a launched
        // test aims the panel at its own scratch directory, and a release
        // build has no seam to honour.
        panel.directoryURL = TestHooks.panelDirectory.map { URL(fileURLWithPath: $0) }
        #endif
        guard panel.runModal() == .OK, let url = panel.url else {
            model.publish("Export cancelled")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            model.publish("Exported to \(url.path)")
        } catch {
            model.publishProblem("\(error)")
        }
    }

    /// The Obsidian folder's door, behind the Settings General tab's
    /// **Choose Folder…**: a plain open panel for directories — the sibling
    /// of the restore flow's panel, the shell owning it outright. The
    /// bookmark is made while the panel's grant is live (the release build's
    /// sandbox keeps it alive through the bookmark even when the grant
    /// itself does not survive the window), the store is written first and
    /// the row moves on the yes, and the one-time bulk import rides right
    /// behind the choice: the folder was just chosen, so every saved 1:1 is
    /// what "import into my vault" means. A cancel is a plain report,
    /// export's rule for the same reason: nothing went wrong.
    public static func runChooseObsidianFolder(model: AppModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        #if DEBUG
        // The open panel's directory seam, the restore flow's twin: a
        // launched test aims the panel at its own scratch directory, and a
        // release build has no seam to honour.
        panel.directoryURL = TestHooks.panelDirectory.map { URL(fileURLWithPath: $0) }
        #endif
        guard panel.runModal() == .OK, let url = panel.url else {
            model.publish("Obsidian folder choice cancelled")
            return
        }
        // The bookmark first, while the panel's grant is live — a bookmark
        // made outside a user-selected-access grant carries no grant. The
        // two halves of the choice ride together or the switch does not
        // happen at all.
        do {
            try Self.storeObsidianChoice(model: model, url: url)
        } catch {
            model.publishProblem("\(error)")
            return
        }
        do {
            let count = try model.obsidianSync.syncAll()
            model.publish("Imported \(count) 1:1s to \(url.path)")
        } catch {
            model.publishProblem("Obsidian sync: \(error)")
        }
    }

    /// Storing the folder choice: the security-scoped bookmark and the path
    /// ride together, or the switch is aborted whole. A bookmark that will
    /// not be made aborts here with the path untouched — the old choice
    /// stands as one pair. A path store that fails after the bookmark is
    /// put back, so the two never stand mismatched: the new path with the
    /// old bookmark would resolve the export at a folder nobody chose.
    static func storeObsidianChoice(model: AppModel, url: URL) throws {
        let data = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let previousBookmark = UserDefaults.standard.data(forKey: ObsidianSync.bookmarkDefaultsKey)
        UserDefaults.standard.set(data, forKey: ObsidianSync.bookmarkDefaultsKey)
        do {
            try model.service.setObsidianFolder(url.path)
        } catch {
            if let previousBookmark {
                UserDefaults.standard.set(previousBookmark, forKey: ObsidianSync.bookmarkDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ObsidianSync.bookmarkDefaultsKey)
            }
            throw error
        }
    }

    /// The restore flow, called from the floor claim behind File → Restore
    /// from Backup… / ⌘O. A plain open panel run modally, the sibling of
    /// export's save panel: the same user-selected read-write grant that lets
    /// the app write where the user pointed is what lets it read there. The
    /// file is sequenced ahead of the question (read, `checkRestoreJson`,
    /// `currentCounts`, and the dialog last), so a file that is not a backup
    /// refuses with Rust's one sentence and shows no dialog — nothing written
    /// anywhere. A dismissed panel is a plain report, export's rule for the
    /// same reason: nothing went wrong, the user changed their mind.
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
    /// due card and the "Undo Last Restore" menu. The guard before the dialog
    /// is one question — the card is drawn from a stat, and the file can be
    /// gone by the time it is tapped — so a missing copy says so plainly,
    /// re-reads availability — the card goes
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
    static func promptRestore(_ model: AppModel, undo: Bool, source: URL) {
        let text: String
        do {
            text = try Self.readBackup(source)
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

    /// A backup is at most this many bytes: a JSON dump of one small
    /// 1:1 database, not a file-system tour. The cap stands ahead of the
    /// read so an oversized file never reaches the main-actor validation as
    /// an unbounded load — and the size is re-checked after the read, since
    /// the file can grow between the two.
    static let restoreMaxBytes = 64 * 1024 * 1024

    /// The backup read, guarded: a regular file only (a symlink resolves to
    /// what it points at, and the target's kind is what counts — a directory,
    /// a FIFO, or a device is refused before a byte is read), and the byte
    /// cap above. The text is decoded UTF-8 exactly as the flow always did.
    static func readBackup(_ url: URL, maxBytes: Int = restoreMaxBytes) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw TomError(message: "The backup is not a regular file — pick the backup file itself")
        }
        if let size = values.fileSize, size > maxBytes {
            throw TomError(message: "The backup is too large to be a TOM backup — nothing was read")
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxBytes else {
            throw TomError(message: "The backup is too large to be a TOM backup — nothing was read")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw TomError(message: "The backup's bytes are not valid UTF-8")
        }
        return text
    }
}
