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
// is told by colour alone. The control layer (toolbar, sidebar and the
// floating report banners) is where Liquid Glass lives, and a button
// follows its host: the content's buttons are flat `.borderless`, and only
// the buttons that sit on glass — the calendar popover's doors — wear
// `.glass`; the content shapes themselves stay solid.

/// The one corner shape for content surfaces — cards, notices, the person's
/// info block — continuous, so it sits concentric with the window's own
/// rounded corners and the glass controls around it.
let tomCardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

/// A screen's nothing-to-see moment: a dimmed symbol above the sentence.
/// The words stay the long-standing tested sentence verbatim — the symbol
/// is decoration beside them (hidden from accessibility), the house rule.
struct EmptyState: View {
    let systemImage: String
    let words: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(words)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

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
        // The one card surface every screen shares — the grouped queues' own
        // recipe (secondary background, hairline stroke), so a card reads as
        // a card on every screen.
        .background(fill, in: tomCardShape)
        .overlay(tomCardShape.strokeBorder(.separator.opacity(0.5)))
    }

    private var fill: AnyShapeStyle {
        switch tone {
        case .neutral: AnyShapeStyle(.background.secondary)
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

/// The body every editing sheet shares: its title as a plain `Text` above a
/// grouped form (a visible sentence the tests find by value — never a
/// navigation title, which would vend no value), then the form itself. The
/// sheet's own Cancel and Save are the caller's, placed in the sheet's
/// standard action positions with `.toolbar` so they look and key like every
/// other macOS sheet. `hidden` carries the debug leaves (the walk's report,
/// a dialog's identifier leaf) as an overlay behind the title, so their
/// clear text takes no room in the layout and is never a form row.
struct FormSheet<Content: View, Hidden: View>: View {
    let title: String
    /// The sheet's opening width. Most sheets keep the shared 460; the record
    /// sheet opens wider (552) so its notes box has room to grow.
    var idealWidth: CGFloat = 460
    @ViewBuilder var content: () -> Content
    @ViewBuilder var hidden: () -> Hidden

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) {
                    hidden()
                        .fixedSize()
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Form {
                content()
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 460, idealWidth: idealWidth, maxWidth: 640)
    }
}

/// The body the three confirmations share — archive a person, delete a
/// meeting, replace the database: an alert's shape, because that is what
/// each of them is. A large symbol, the question as its title, the
/// consequence beneath it in secondary text, then whatever detail the
/// question needs (the restore's counts table). Each line stays its own
/// `Text`, so the question and its promise are read by value as before. The
/// buttons are the caller's: Cancel in `.cancellationAction`, and the one
/// that changes something in `.destructiveAction` with `role: .destructive`
/// — never `.confirmationAction`, because on macOS that slot makes its
/// button the window's default and Return presses it. Witnessed in this
/// redesign: with the archive button there, a bare Return on the open sheet
/// archived the person. Return must never answer a destructive question.
struct ConfirmSheet<Content: View, Hidden: View>: View {
    let systemImage: String
    var tint: Color = .orange
    let title: String
    let message: String
    @ViewBuilder var content: () -> Content
    @ViewBuilder var hidden: () -> Hidden

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                    .background(alignment: .topLeading) {
                        hidden()
                            .fixedSize()
                            .allowsHitTesting(false)
                    }
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 440)
    }
}

extension ConfirmSheet where Content == EmptyView {
    init(
        systemImage: String, tint: Color = .orange, title: String, message: String,
        @ViewBuilder hidden: @escaping () -> Hidden
    ) {
        self.init(
            systemImage: systemImage, tint: tint, title: title, message: message,
            content: { EmptyView() }, hidden: hidden
        )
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

/// The one colour a person wears, from their stored `colorSeed`: the seed
/// wrapped into the wheel the way `((seed % 360) + 360) % 360` does (a
/// negative seed stays in the wheel). Brightness sits high enough that the
/// white initial keeps its contrast on the hues the wheel can hand out
/// (yellow and its neighbours are the worst case). The redesign's
/// one-colour rule in one place — the due queue, the people list, and the
/// calendar's chips all ask here, so the same person is the same colour on
/// every screen by construction.
func personTint(_ colorSeed: Int64) -> Color {
    let hue = Double((colorSeed % 360 + 360) % 360) / 360
    return Color(hue: hue, saturation: 0.5, brightness: 0.65)
}

/// A person's monogram: the capitalized initial on a circle of their
/// `personTint`. The same person wears the same colour on the due queue and in
/// the people list. Hidden from accessibility: the name beside it already says
/// who it is.
struct PersonAvatar: View {
    let name: String
    let colorSeed: Int64
    var size: CGFloat = 32

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(size >= 32 ? .headline : .subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(personTint(colorSeed)))
            .accessibilityHidden(true)
    }
}
