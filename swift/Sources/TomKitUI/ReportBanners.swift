import SwiftUI
import TomKit

/// The queue of sentences the app publishes — Dart's snack bars, which
/// stacked rather than replaced: a feed that failed and a feed that
/// reported counts in the same pass were two facts, and the old UI showed
/// both. Dart's bars timed out on their own; these do not yet — Task 15
/// gives them the dismissal the queue already supports. Plain text on a
/// material, oldest first, and deliberately not hit-testable: a banner over
/// a row must not steal that row's click, because the sentence it carries
/// is a report, not a control.
@MainActor
public struct ReportBanners: View {
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .center, spacing: 8) {
            ForEach(model.reports.visible) { report in
                Text(report.text)
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.top, 8)
        .allowsHitTesting(false)
    }
}
