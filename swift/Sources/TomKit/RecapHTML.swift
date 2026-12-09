import Foundation

// The email body's HTML projection (plan 2026-12-09-recap-html-email). The
// mail client receives the writer's formatting, not its markers: the same
// `parseMarkdownBlocks` output the plain projection and the viewer render,
// emitted as an HTML *fragment* — no document, no `<head>`, no CSS,
// semantic tags only. One tokenizer feeds it: `inlineRuns` in
// `RecapDraft.swift` is the single token walk, so the HTML body and the
// plain pasteboard text cannot drift; the exact-output tests pin both
// projections against the same inputs.

/// The email body for the three fields, as HTML: TOM's headings over the
/// rendered fields, empty sections omitted. Every field heading pins to
/// `<h2>` — one level everywhere — while the writer's own heading blocks
/// render at the level they wrote (`#`…`######` → `<h1>`…`<h6>`): a
/// writer's `##` is an `<h2>` too, but a *different element* — TOM's field
/// heading is emitted per section of the recap, the writer's heading block
/// per parsed block — so the two stay structurally apart even at the same
/// level, and the writer's structure survives. Block separation is
/// structural: every block emits its own element, so no two adjacent blocks
/// can merge (the plain projection's finding-2 lesson, carried over).
public func recapHTML(roses: String, thorns: String, helpNeeded: String) -> String {
    let sections: [(heading: String, field: String)] = [
        ("Roses", roses), ("Thorns", thorns), ("Help Needed", helpNeeded),
    ]
    var parts: [String] = []
    for section in sections {
        let trimmed = section.field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        parts.append("<h2>\(escapeHTML(section.heading))</h2>")
        parts.append(contentsOf: htmlBlocks(parseMarkdownBlocks(trimmed)))
    }
    return parts.joined(separator: "\n")
}

/// Parsed blocks → HTML elements, one per block. Consecutive items of one
/// kind group into a single `<ul>`/`<ol>`; a kind switch or any other
/// block closes the open list. Headings render at their own level.
private func htmlBlocks(_ blocks: [MarkdownBlock]) -> [String] {
    var elements: [String] = []
    var openList: String? = nil
    func closeList() {
        if let tag = openList {
            elements.append(tag.replacing("<", with: "</"))
            openList = nil
        }
    }
    for block in blocks {
        switch block {
        case .unorderedItem(let inline):
            if openList != "<ul>" {
                closeList()
                openList = "<ul>"
                elements.append("<ul>")
            }
            elements.append("<li>\(inlineHTML(inline))</li>")
        case .orderedItem(_, let inline):
            if openList != "<ol>" {
                closeList()
                openList = "<ol>"
                elements.append("<ol>")
            }
            elements.append("<li>\(inlineHTML(inline))</li>")
        case .quote(let inline):
            closeList()
            elements.append("<blockquote>\(inlineHTML(inline))</blockquote>")
        case .heading(let level, let inline):
            closeList()
            elements.append("<h\(level)>\(inlineHTML(inline))</h\(level)>")
        case .paragraph(let inline):
            closeList()
            elements.append("<p>\(inlineHTML(inline))</p>")
        case .rule:
            closeList()
            elements.append("<hr>")
        }
    }
    closeList()
    return elements
}

/// Inline markdown → HTML: the runs' styling becomes tags, and each parsed
/// link becomes one anchor. The anchor is keyed on the link's *identity*
/// (`InlineRun.linkID`), not its URL or styling: one link whose label
/// carries mixed emphasis is still one anchor with the styling inside it,
/// and two adjacent links never merge even at the same URL. The anchor
/// opens at the link's first run and closes when the link ends, outside the
/// styling stack — so emphasis spanning a link (`` *see [docs](url)* ``)
/// stays open across it — and at a link boundary the styling that ends
/// closes *before* the anchor opens, so an anchor never wraps a style that
/// already ended (crossed tags). The styling tags nest in the source's own
/// order — `emphasisSpans` is outermost first — so a span wrapping a link
/// stays open across the anchor and a label's internal styling closes
/// inside it; between runs the prefix walk closes from the divergence point
/// inward-out and reopens what is missing, matching open tags to wanted ones
/// by span IDENTITY, never by tag name — a label's new `<em>` never
/// inherits an outer `<em>`'s open tag.
private func inlineHTML(_ text: String) -> String {
    var out = ""
    var open: [(open: String, close: String, id: Int)] = []
    var openLinkID: Int? = nil
    var openLinkURL: String? = nil
    var anchorOpen = false
    var anchorStyleDepth = 0
    func closeLink() {
        if anchorOpen {
            // The label's styling opened inside the anchor closes with it;
            // styling that predates the link (spanning it) stays open.
            while open.count > anchorStyleDepth {
                out += open.removeLast().close
            }
            out += "</a>"
            anchorOpen = false
        } else if let url = openLinkURL, !isClickable(url) {
            // A non-clickable link degrades to its display with the target
            // written once after it — the plain projection's link shape.
            out += " (\(escapeHTML(url)))"
        }
        openLinkID = nil
        openLinkURL = nil
    }

    for run in inlineRuns(text) {
        let linkChanged = run.linkID != openLinkID
        let wanted = styleTags(for: run)

        // A link that ends here: its anchor closes — the styling it opened
        // inside closes with it — before this run's styling is touched.
        if linkChanged {
            closeLink()
            openLinkID = run.linkID
            openLinkURL = run.url
        }

        // Close the styling that ends at this boundary BEFORE a new anchor
        // opens: an anchor must never wrap a style that already ended
        // (crossed tags — `` `code`[label](url) ``). The shared prefix is
        // matched by span IDENTITY, not tag name: a label's new `<em>` is a
        // different span from an outer `<em>` that is still open, so it
        // closes the outer one and opens its own inside the anchor instead
        // of inheriting the open tag.
        var shared = 0
        while shared < min(open.count, wanted.count), open[shared].id == wanted[shared].id {
            shared += 1
        }
        while open.count > shared {
            out += open.removeLast().close
        }

        // A clickable link starts here: its anchor opens inside the styling
        // that spans it (the ending styling already closed above).
        if linkChanged, let url = run.url, isClickable(url) {
            out += "<a href=\"\(escapeHTML(url))\">"
            anchorOpen = true
            anchorStyleDepth = open.count
        }

        guard !run.text.isEmpty else { continue }
        for tag in wanted[shared...] {
            out += tag.open
            open.append(tag)
        }
        out += escapeHTML(run.text)
    }
    closeLink()
    while let tag = open.popLast() { out += tag.close }
    return out
}

/// The styling tags one run wants, in the source's own nesting order —
/// `emphasisSpans` is outermost first (2 bold, 1 italic), each tag carrying
/// its span's identity, so a span that wraps a link stays outside the
/// anchor and a label's internal styling nests inside it; the booleans alone
/// cannot say which is outside, nor which `<em>` is which. Code is always
/// innermost, and every code span carries its own id from the shared
/// allocator — a label's code span is its own identity, so it never inherits
/// an outer `<code>`'s open tag across an anchor boundary. The link's
/// anchor is not here: it wraps the whole label by link identity.
private func styleTags(for run: InlineRun) -> [(open: String, close: String, id: Int)] {
    var tags: [(open: String, close: String, id: Int)] = []
    for span in run.emphasisSpans {
        tags.append((
            open: span.length == 2 ? "<strong>" : "<em>",
            close: span.length == 2 ? "</strong>" : "</em>",
            id: span.id))
    }
    if run.code { tags.append(("<code>", "</code>", run.codeID ?? -1)) }
    return tags
}

/// Whether a link stays clickable: its scheme is one the mail client
/// renders as an anchor — `http`, `https`, `mailto` (case-insensitive).
/// Anything else — a bare host, an unknown scheme, no scheme at all — is
/// not clickable, and the projection degrades it to its display text.
private func isClickable(_ url: String) -> Bool {
    guard let colon = url.firstIndex(of: ":"), colon > url.startIndex else { return false }
    let scheme = url[..<colon]
    let wellFormed = scheme.allSatisfy {
        $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "."
    }
    guard wellFormed else { return false }
    switch scheme.lowercased() {
    case "http", "https", "mailto": return true
    default: return false
    }
}

/// The fragment's escaping: `&`, `<`, `>`, `"` survive as entities — the
/// attribute context needs the quote, the text context is harmless with
/// it. `&` first, so the entities it builds survive.
private func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}
