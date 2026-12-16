import SwiftUI
import TomKit

/// Renders a meeting's markdown the way the viewer and the editor's Preview
/// read it: `parseMarkdownBlocks` splits the text (TomKit's hand-rolled
/// subset parser), and each block draws its own chrome here — headings in
/// scaled fonts, list items with their glyph and a hanging indent, quotes as
/// indented secondary text, rules as dividers — while every block's inline
/// content goes through Foundation's `AttributedString(markdown:)`, which
/// keeps bold, italic, code, links and strikethrough and strips the markers.
/// Text outside the subset arrives as paragraph text and renders as one;
/// nothing the parser produced can be dropped here.
struct MarkdownText: View {
    let markdown: String

    init(_ markdown: String) {
        self.markdown = markdown
    }

    var body: some View {
        let blocks = parseMarkdownBlocks(markdown)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let inline):
            Text(inlineRuns(inline))
                .font(headingFont(level: level))
                .fontWeight(.semibold)
        case .unorderedItem(let inline):
            listItem(glyph: "•", inline: inline)
        case .orderedItem(let number, let inline):
            listItem(glyph: "\(number).", inline: inline)
        case .quote(let inline):
            Text(inlineRuns(inline))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
        case .paragraph(let inline):
            Text(inlineRuns(inline))
        case .rule:
            Divider()
        }
    }

    /// One list line: its glyph beside the words, the words indented so a
    /// wrapped line hangs under the first, never under the marker.
    private func listItem(glyph: String, inline: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(glyph)
                .foregroundStyle(.secondary)
            Text(inlineRuns(inline))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 6)
    }

    /// The block's inline content, markdown-parsed; text the parser cannot
    /// read rides as plain text rather than disappearing. Links are held to
    /// the scheme allowlist below: a disallowed scheme degrades its link to
    /// the label as plain text.
    private func inlineRuns(_ inline: String) -> AttributedString {
        guard let parsed = try? AttributedString(markdown: inline) else {
            return AttributedString(inline)
        }
        return Self.allowlistedLinks(in: parsed)
    }

    /// The link scheme allowlist: `http`, `https`, and `mailto` — the only
    /// schemes a note's link can meaningfully carry. Anything else —
    /// `javascript:`, `data:`, a schemeless target — degrades to its label
    /// as plain text: the words survive, the scheme never becomes a
    /// clickable target.
    static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto"]

    static func isAllowedLink(_ link: URL?) -> Bool {
        guard let scheme = link?.scheme?.lowercased() else { return false }
        return allowedLinkSchemes.contains(scheme)
    }

    /// The parsed inline with every disallowed link degraded: the run's
    /// characters ride on as plain text, its link attribute does not. An
    /// inline with no disallowed link comes back untouched.
    static func allowlistedLinks(in attributed: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in attributed.runs {
            if run.link != nil, !isAllowedLink(run.link) {
                result.append(AttributedString(String(attributed[run.range].characters)))
            } else {
                result.append(attributed[run.range])
            }
        }
        return result
    }

    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: .title2
        case 2: .title3
        case 3: .headline
        default: .subheadline
        }
    }
}