import SwiftUI
import TomKit

/// The Settings window (⌘,): the app's one preference, how often TOM
/// fetches URL feeds on its own. It used to be a picker on the feeds
/// screen, between the add form and the list; one interval applies to every
/// feed (a per-feed choice would be five settings to find), so it belongs
/// to the app rather than to a screen.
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
/// store every time the window appears, never kept only in this view's
/// memory, so it cannot show a different answer than the schedule runs on.
@MainActor
public struct SettingsView: View {
    private let model: AppModel
    @State private var minutes: Int64?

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
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        // The grouped form's footer otherwise sits on the window's bottom
        // edge (the Batch 3 screenshot).
        .padding(.bottom, 12)
        .onAppear {
            // A settings throw never takes the window with it: an unreadable
            // store answers "never", which is `startSchedule`'s own
            // flattening rather than a second sentence.
            minutes = (try? model.service.feedRefreshMinutes()) ?? nil
        }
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
}
