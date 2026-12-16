import SwiftUI
import TomKit

/// The Settings window (⌘,) — the app's preferences and the feeds screen,
/// in the window's two tabs. The main window's sidebar keeps the screens a
/// person works through (Due / Calendar / People); everything that is a
/// window-sized list or a window-sized setting lives here, so the Feeds tab
/// is the feeds screen — the same view, with its own sidebar row in this
/// window — rather than a destination of the shell.
///
/// The sidebar rows are the window's two tabs, in their order: General (the
/// preferences — the feed check interval, the user's own email address, and
/// the Obsidian folder) and Feeds (the screen). The selection lives on the
/// model
/// (`AppModel.settingsTab`) so a window that closes and reopens shows the
/// tab the user was on, and so the feeds doors — the View menu's
/// "Calendar Feeds…" and the feed-problem card — can open the window at the
/// Feeds tab by setting it and bumping `settingsOpenTick` (the shell opens
/// the window on that tick; the tab is already right).
///
/// Only the selected tab's content is mounted: the feeds screen's claims
/// (⌘⇧F, ⌘R) and its debug walk hang off `onAppear`/`onDisappear`, and a
/// `TabView` would leave both tabs' views alive — a General tab showing
/// with the feeds claims held is a lie the router cannot see through.
@MainActor
public struct SettingsView: View {
    @Bindable private var model: AppModel

    public init(model: AppModel) {
        self._model = Bindable(model)
    }

    public var body: some View {
        let content = NavigationSplitView {
            List(selection: $model.settingsTab) {
                row(.general, title: "General", icon: "gearshape",
                    identifier: TomIdentifiers.settingsGeneral)
                row(.feeds, title: "Feeds", icon: "cloud",
                    identifier: TomIdentifiers.settingsFeeds)
            }
            // The rail keeps a narrow floor; the detail keeps the room the
            // feeds list needs.
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            if model.settingsTab == .feeds {
                FeedsView(model: model)
            } else {
                GeneralSettingsView(model: model)
            }
        }
        #if DEBUG
        // When the window closes the walk belongs to the main window again —
        // the same move the go-to-due-list leaf makes. The feeds tab's own
        // appear/dismiss and the router's scope rule agree with it by
        // construction; this is the belt where a window close is not a
        // navigation the harness knew about.
        return content.onDisappear {
            model.setTestFocusScope(.main)
        }
        #else
        return content
        #endif
    }

    private func row(
        _ tab: SettingsTab, title: String, icon: String, identifier: String
    ) -> some View {
        Label(title, systemImage: icon)
            .tag(tab)
            .accessibilityIdentifier(identifier)
    }
}

/// The General tab: the app's preferences — how often TOM fetches URL
/// feeds on its own, and the user's own email address, which the recap
/// email CCs. One interval applies to every feed (a per-feed choice
/// would be five settings to find), so it belongs to the app rather than to
/// any screen.
///
/// The offered list is long-standing tested prose, `(nil, Never)` through
/// `(1440, Every day)`, with its long-standing reason: a handful of choices
/// beats a number field. The bounds the store enforces are wider than this
/// list on purpose — what a person may pick and what the app is able to
/// keep are two different questions.
///
/// The picker keeps its store-first rule through a custom binding:
/// `chooseFeedInterval` writes the store and only returns whether it took,
/// and the picker moves on the yes — "a dropdown that moved to something
/// the store refused would be a promise this app does not keep, and the
/// next launch would quietly put it back". The schedule re-arms inside
/// `chooseFeedInterval` through the store read. What the store holds that
/// is not one of the offered choices — a hand-edited 90 — is inserted at
/// index 0 and shown as itself, because a picker whose current value is
/// missing from its items cannot show it. The interval is read from the
/// store every time the tab appears, never kept only in this view's
/// memory, so it cannot show a different answer than the schedule runs on.
///
/// The email field commits at commit points — Return, focus loss, and the
/// tab's disappearance — not on every keystroke: each write is a synchronous
/// store commit, and typing should not pay for one per character.
/// Store-first still holds at commit time: afterwards the field shows the
/// store's own answer, and a failed write publishes the store's sentence and
/// puts the field back on the store's value. The address is read from the
/// store on appear for the same reason the interval is — the screen must
/// never show a different answer than the recap's CC runs on.
///
/// The Obsidian section is one switch, off by default: the export runs
/// only while a folder stands, and the switch reads the store for exactly
/// that — on is a chosen folder, off is its absence. Turning it on opens
/// the folder door (`TomRootView.runChooseObsidianFolder`), which owns the
/// choice, the bookmark, the store write, and the one-time bulk import; a
/// canceled panel leaves the switch off, because the store still answers
/// no folder. Turning it off writes the chosen-blank row and takes the
/// bookmark with it — files already written stay the user's. The folder
/// row, **Choose Folder…**, and **Sync now** stand only while it is on.
@MainActor
private struct GeneralSettingsView: View {
    private let model: AppModel
    @State private var minutes: Int64?
    @State private var email = ""
    @State private var folder: String?
    @FocusState private var emailFocused: Bool

    private static let intervals: [(minutes: Int64?, label: String)] = [
        (nil, "Never"),
        (15, "Every 15 minutes"),
        (60, "Every hour"),
        (360, "Every 6 hours"),
        (1440, "Every day"),
    ]

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                LabeledContent("Meeting note schema") {
                    Text(NSHomeDirectory() + "/.tom/schema.json")
                        .textSelection(.enabled)
                        .accessibilityIdentifier(TomIdentifiers.schemaPath)
                }
            }
            Section {
                Picker("Check URL feeds", selection: intervalChoice) {
                    ForEach(intervalOptions, id: \.label) { option in
                        Text(option.label).tag(option.minutes)
                    }
                }
                .accessibilityIdentifier(TomIdentifiers.feedInterval)
            } footer: {
                Text("How often TOM fetches on its own")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("Your email address", text: $email)
                    .accessibilityIdentifier(TomIdentifiers.userEmail)
                    .focused($emailFocused)
                    .onSubmit(commitEmail)
                    .onChange(of: emailFocused) { _, focused in
                        if !focused { commitEmail() }
                    }
            } footer: {
                Text("CC'd on recap emails — blank means no CC")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                // The export is one switch, off by default — "off" is the
                // absence of a folder, and nothing is written. Turning it on
                // opens the folder door, which owns the choice, the
                // bookmark, the store write, and the bulk import; a canceled
                // panel leaves the switch off, because the binding reads the
                // store and the store still answers no folder. Turning it
                // off takes the folder and the bookmark with it — files
                // already written are the user's to keep.
                Toggle("Export 1:1s to Obsidian", isOn: Binding(
                    get: { folder != nil },
                    set: { enabled in
                        if enabled {
                            TomRootView.runChooseObsidianFolder(model: model)
                            // The store is read back after the door: it owns
                            // the choice, the panel, the bookmark, and the
                            // bulk import, and the switch shows whatever the
                            // store now answers.
                            folder = (try? model.service.obsidianFolder()) ?? nil
                        } else {
                            do {
                                try model.service.setObsidianFolder(nil)
                                // The bookmark goes with the choice: it
                                // stands for a folder nobody has chosen any
                                // more.
                                UserDefaults.standard.removeObject(
                                    forKey: ObsidianSync.bookmarkDefaultsKey
                                )
                                folder = nil
                            } catch {
                                model.publishProblem("\(error)")
                            }
                        }
                    }
                ))
                .accessibilityIdentifier(TomIdentifiers.obsidianEnabled)
                if folder != nil {
                    LabeledContent("Obsidian folder", value: folder ?? "Not chosen")
                        .accessibilityIdentifier(TomIdentifiers.obsidianFolder)
                    Button("Choose Folder…") {
                        TomRootView.runChooseObsidianFolder(model: model)
                        // The store is read back after the door: it owns the
                        // choice, the panel, the bookmark, and the bulk
                        // import, and the row shows whatever the store now
                        // answers.
                        folder = (try? model.service.obsidianFolder()) ?? nil
                    }
                    .accessibilityIdentifier(TomIdentifiers.obsidianChooseFolder)
                    Button("Sync now") {
                        do {
                            let count = try model.obsidianSync.syncAll()
                            model.publish("Synced \(count) 1:1s to the Obsidian folder")
                        } catch {
                            model.publishProblem("\(error)")
                        }
                    }
                    .accessibilityIdentifier(TomIdentifiers.obsidianSyncNow)
                }
            } footer: {
                Text("While on, each 1:1 is written to One on Ones/<Person>/<date>.md in the chosen folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // The window sizes to its two sections and their captions; a
        // scroller on it — visible whenever a mouse is attached — scrolls
        // nothing and reads as a flaw on a window that never scrolls.
        .scrollIndicators(.hidden)
        .onAppear {
            // A settings throw never takes the window with it: an unreadable
            // store answers "never", which is `startSchedule`'s own
            // flattening rather than a second sentence.
            minutes = (try? model.service.feedRefreshMinutes()) ?? nil
            // The same flattening for the address: an unreadable store
            // answers "no address", the only reading the field can show.
            email = (try? model.service.userEmail()) ?? ""
            // And for the folder: an unreadable store answers "no folder",
            // which is what the export runs on.
            folder = (try? model.service.obsidianFolder()) ?? nil
            // The form takes the caret the way a real macOS form does when
            // it opens — the person form's own grant — which is also the
            // grant the suite's typing channel waits for.
            emailFocused = true
        }
        // The tab unmounts on a switch and the window closes through here
        // too: the typed address commits when the field goes away, so it can
        // never be left living only in this view's memory.
        .onDisappear { commitEmail() }
    }

    /// The offered choices plus whatever number the store is holding that is
    /// not one of them, inserted at index 0.
    private var intervalOptions: [(minutes: Int64?, label: String)] {
        var options = Self.intervals
        if let minutes, !options.contains(where: { $0.minutes == minutes }) {
            options.insert((minutes, "Every \(minutes) minutes"), at: 0)
        }
        return options
    }

    /// The store is written FIRST, and the picker's value moves only after
    /// the store accepted — on a refusal nothing is reassigned, the getter
    /// still answers the old number, and the live schedule was never touched.
    private var intervalChoice: Binding<Int64?> {
        Binding(
            get: { minutes },
            set: { choice in
                if model.chooseFeedInterval(minutes: choice) {
                    minutes = choice
                }
            }
        )
    }

    /// The email field's commit: the write happens at commit points —
    /// onSubmit, focus loss, the tab's disappearance — never per keystroke,
    /// so typing pays no synchronous store commit per character. The core
    /// does the trimming and the blank-is-nothing cleaning; a failed write
    /// publishes the store's own sentence. Afterwards the field re-reads the
    /// store's answer, so the invariant holds at commit time: the field never
    /// shows an address the store did not accept.
    private func commitEmail() {
        do {
            try model.service.setUserEmail(email)
        } catch {
            model.publishProblem("\(error)")
        }
        email = (try? model.service.userEmail()) ?? ""
    }
}
