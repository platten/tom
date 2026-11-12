import SwiftUI
import TomKit

/// The queue of sentences the app publishes — the old app's snack bars, which
/// stacked rather than replaced: a feed that failed and a feed that
/// reported counts in the same pass were two facts, and the old UI showed
/// both. The old app's bars timed out on their own; these live until dismissed —
/// Task 15 gave the queue its dismissal, so every banner carries its own
/// xmark button and a sentence that outlived its moment can be pressed
/// away without waiting for a timer the user never asked for. That button
/// is why this stack is hit-testable now (the old "a banner must not steal
/// a row's click" rule died with the dismissal it was protecting against
/// having none); a banner is still a report, not a control, except for the
/// one press that ends it. Problem sentences — a failed fetch, a refused
/// restore, anything the old UI put in a red snack bar — read red on a
/// red-touched material; ordinary ones keep the plain material.
@MainActor
public struct ReportBanners: View {
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .center, spacing: 8) {
            ForEach(model.reports.visible) { report in
                HStack(spacing: 8) {
                    Text(report.text)
                        .font(.callout)
                        .foregroundStyle(report.problem ? Color.red : Color.primary)
                    Button {
                        model.reports.dismiss(id: report.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(TomIdentifiers.reportDismiss)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if report.problem {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.red.opacity(0.45), lineWidth: 1)
                    }
                }
            }
        }
        .padding(.top, 8)
    }
}
