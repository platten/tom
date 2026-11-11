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
}
