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
/// `<h2>` — one level everywhere — so the email's section headings never
/// collide with the writer's own heading blocks, which render at the level
/// they wrote (`#`…`######` → `<h1>`…`<h6>`). Block separation is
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

/// Inline markdown → HTML: the runs' styling becomes tags. Tag order is
/// pinned — `<strong>`, `<em>`, `<a href>`, `<code>`, outermost first —
/// because a run's flags do not record the source's nesting order (a bold
/// link and a link wrapping bold build the same run); the orders render
/// alike and the suite pins one. The pairing walk nests every pair, so the
/// open tags always share a prefix with the next run's wanted tags: close
/// from the divergence point inward-out, then open what is missing.
private func inlineHTML(_ text: String) -> String {
    var out = ""
    var open: [(open: String, close: String)] = []
    for run in inlineRuns(text) {
        guard !run.text.isEmpty else { continue }
        let wanted = tags(for: run)
        var shared = 0
        while shared < min(open.count, wanted.count), open[shared].open == wanted[shared].open {
            shared += 1
        }
        while open.count > shared {
            out += open.removeLast().close
        }
        for tag in wanted[shared...] {
            out += tag.open
            open.append(tag)
        }
        out += escapeHTML(run.text)
    }
    while let tag = open.popLast() { out += tag.close }
    return out
}

/// The tags one run wants, outermost first — the pinned order.
private func tags(for run: InlineRun) -> [(open: String, close: String)] {
    var tags: [(open: String, close: String)] = []
    if run.strong { tags.append(("<strong>", "</strong>")) }
    if run.emphasis { tags.append(("<em>", "</em>")) }
    if let url = run.url { tags.append(("<a href=\"\(escapeHTML(url))\">", "</a>")) }
    if run.code { tags.append(("<code>", "</code>")) }
    return tags
}

/// The fragment's escaping: `&`, `<`, `>` survive as entities. `&` first,
/// so the entities it builds survive.
private func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}
