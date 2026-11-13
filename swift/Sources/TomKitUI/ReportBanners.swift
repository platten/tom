import SwiftUI
import TomKit

/// The queue of sentences the app publishes, stacked rather than replaced: a
/// feed that failed and a feed that reported counts in the same pass are two
/// facts, and both show. These do not time out on their own — every banner
/// carries its own xmark button, and a sentence that outlived its moment can
/// be pressed away without waiting for a timer the user never asked for.
/// That button is why this stack is hit-testable now: not stealing a row's
/// click was a rule for a banner with nothing to press, and this one has
/// one; a banner is still a report, not a control, except for the one press
/// that ends it.
///
/// The banners float over whichever screen is up, which makes them part of
/// the control layer rather than the content — so they are Liquid Glass
/// capsules, the one place the app draws glass of its own (the sidebar,
/// toolbar and sheets get theirs from the system). They share one
/// `GlassEffectContainer` because glass cannot sample other glass: stacked
/// capsules in separate containers would each refract the content beneath
/// differently. Problem sentences — a failed fetch, a refused restore — tint
/// their glass red and lead with a warning symbol, so the difference is not
/// carried by colour alone; the sentence itself stays the primary colour so
/// it reads against the tint. Banners slide in from the top and fade out,
/// unless the user has asked for reduced motion.
@MainActor
public struct ReportBanners: View {
    private let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .center, spacing: 8) {
                ForEach(model.reports.visible) { report in
                    banner(report)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .move(edge: .top).combined(with: .opacity)
                        )
                }
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.reports.visible)
    }

    private func banner(_ report: Report) -> some View {
        HStack(spacing: 8) {
            if report.problem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            Text(report.text)
                .font(.callout)
                .foregroundStyle(.primary)
            Button {
                model.reports.dismiss(id: report.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier(TomIdentifiers.reportDismiss)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(
            report.problem ? .regular.tint(.red.opacity(0.25)) : .regular,
            in: .capsule
        )
    }
}
