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
/// answer — and the detail shows the due queue anyway, because Dart's home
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
        // The shell's own toolbar holds Export — Dart put it in the home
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
        // Dart's snack bars did — the shell hosts them because every screen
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
    /// Export does). Dart waited on a platform channel to show a panel for
    /// it; the native shell owns its panel outright — `NSSavePanel` run
    /// modally on the main actor, which is what macOS apps have always done
    /// with save panels. The panel proposes the stamped name; whatever the
    /// user chooses wins over it, and the success sentence names the chosen
    /// path exactly as Dart's did. A cancel is a plain report, not a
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
}
