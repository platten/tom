import SwiftUI

// The shared visual vocabulary: the few shapes every screen draws, written
// once so no screen hand-tunes a heading, a card or a status word of its own.
//
// Two rules hold across all of it. First, every sentence stays its own
// `Text` — the flow tests find what the screen says by each text's value, so
// a decoration (a status symbol, a card icon) sits beside the words as a
// sibling hidden from accessibility, never wrapped around them. Second,
// colour only ever repeats what the words already say: red is overdue or a
// problem, orange is due today, and each also carries a symbol, so no state
// is told by colour alone. The control layer (toolbar, sidebar, sheets and
// the floating report banners) is where Liquid Glass lives; these content
// shapes stay solid.

/// The one corner shape for content surfaces — cards, notices, the person's
/// info block — continuous, so it sits concentric with the window's own
/// rounded corners and the glass controls around it.
let tomCardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

/// A section's heading inside a screen ("Open items", "Next 14 days",
/// "Meetings"): one voice for all of them, a step below the screen's title.
///
/// Deliberately *without* the `.isHeader` accessibility trait, here and on
/// `pageTitle`: on macOS a heading-traited `Text` stops vending its words
/// as its accessibility value — the redesign's first UI run read `""` from
/// "Due for a 1:1 (1)", "People" and "Open items" the moment the trait went
/// on, failing five tests that find what a screen says by value — so the
/// headings stay plain static text, as they have always been.
struct SectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.top, 8)
    }
}

/// A screen's own title line, while it still lives in the content rather
/// than the toolbar. Kept to one size so Due, People and a person's name
/// read as the same level (no heading trait — see `SectionHeader`).
extension View {
    func pageTitle() -> some View {
        font(.title2.weight(.semibold))
    }
}

/// A notice that stands above a screen's content: a feed that did not
/// refresh, an undo the database can still honour, an archived person.
/// Icon, a headline and a detail line, with an optional trailing control.
/// A problem tints the card and its icon red; anything else is neutral.
struct NoticeCard<Accessory: View>: View {
    enum Tone {
        case neutral
        case problem
    }

    let systemImage: String
    let title: String
    let detail: String
    var tone: Tone = .neutral
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tone == .problem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            accessory()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: tomCardShape)
    }

    private var fill: AnyShapeStyle {
        switch tone {
        case .neutral: AnyShapeStyle(.fill.quaternary)
        case .problem: AnyShapeStyle(Color.red.opacity(0.12))
        }
    }
}

extension NoticeCard where Accessory == EmptyView {
    init(systemImage: String, title: String, detail: String, tone: Tone = .neutral) {
        self.init(
            systemImage: systemImage, title: title, detail: detail, tone: tone
        ) { EmptyView() }
    }
}

/// The press style for a whole card that is itself the button (the problem
/// and undo cards): no bezel of its own, a soft highlight while the pointer
/// is over it, and a dip while pressed — so a card that does something looks
/// like it does something.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardButtonBody(configuration: configuration)
    }

    private struct CardButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .overlay {
                    tomCardShape
                        .fill(.primary.opacity(configuration.isPressed ? 0.08 : hovering ? 0.04 : 0))
                }
                .contentShape(tomCardShape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Where someone stands in the due queue, as a word with a matching symbol:
/// booked (calm), overdue (red), due today (orange). The word is the `Text`
/// the tests read; the symbol is decoration beside it.
struct StatusLabel: View {
    enum Status {
        case scheduled
        case overdue(days: Int)
        case dueToday
    }

    let status: Status

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(word)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(color)
    }

    private var word: String {
        switch status {
        case .scheduled: "scheduled"
        case .overdue(let days): "\(days)d overdue"
        case .dueToday: "due today"
        }
    }

    private var symbol: String {
        switch status {
        case .scheduled: "calendar.badge.checkmark"
        case .overdue: "exclamationmark.circle.fill"
        case .dueToday: "clock.fill"
        }
    }

    private var color: AnyShapeStyle {
        switch status {
        case .scheduled: AnyShapeStyle(.secondary)
        case .overdue: AnyShapeStyle(.red)
        case .dueToday: AnyShapeStyle(.orange)
        }
    }
}
