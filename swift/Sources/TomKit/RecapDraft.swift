import Foundation

// The recap email's assembly (spec §1). The email is the destination, so the
// body is plain text, not markdown: TOM owns the headings ("Roses", "Thorns",
// "Help Needed") and their order, the fields project through the same block
// parser the viewer renders with — bullets and numbers keep their wording,
// a link keeps its text and URL, quote marks drop, inline emphasis strips —
// so the raw and polished paths cannot drift. Other Notes is structurally
// out: the recap is about the meeting's outcomes, not its transcript.

/// The three note fields as values — the polisher seam's currency. `Codable`
/// because the hook decodes it; the explicit public init because a Codable
/// struct's memberwise init is internal otherwise.
public struct RecapSections: Codable, Equatable, Sendable {
    public var roses: String
    public var thorns: String
    public var helpNeeded: String

    public init(roses: String, thorns: String, helpNeeded: String) {
        self.roses = roses
        self.thorns = thorns
        self.helpNeeded = helpNeeded
    }
}

/// The email draft: subject and body, both pinned sentences the compose hand-off pre-fills.
public struct RecapDraft: Equatable, Sendable {
    public var subject: String
    public var body: String
}

/// The email body for the three fields: TOM's headings over the projected
/// fields, empty sections omitted, sections separated by a blank line.
public func recapBody(roses: String, thorns: String, helpNeeded: String) -> String {
    let sections: [(heading: String, field: String)] = [
        ("Roses", roses), ("Thorns", thorns), ("Help Needed", helpNeeded),
    ]
    var blocks: [String] = []
    for section in sections {
        let trimmed = section.field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        blocks.append(section.heading + "\n" + projectMarkdown(trimmed))
    }
    return blocks.joined(separator: "\n\n")
}

/// The draft (subject + body), or nil when all three fields are blank
/// (trimmed-empty counts as blank — the viewer disables Prepare Recap on it).
public func makeRecapDraft(
    roses: String, thorns: String, helpNeeded: String,
    personName: String, occurredAt: Date
) -> RecapDraft? {
    let blank = [roses, thorns, helpNeeded].allSatisfy {
        $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard !blank else { return nil }
    return RecapDraft(
        subject: "Recap: 1:1 with \(personName) — \(ymd(occurredAt))",
        body: recapBody(roses: roses, thorns: thorns, helpNeeded: helpNeeded)
    )
}

// MARK: - The projection

/// Markdown → plain text, block by block. Reuses `parseMarkdownBlocks` so
/// the projection cannot drift from what the viewer renders.
private func projectMarkdown(_ text: String) -> String {
    let lines = parseMarkdownBlocks(text).map { block -> String in
        switch block {
        case .unorderedItem(let inline): "- \(projectInline(inline))"
        case .orderedItem(let number, let inline): "\(number). \(projectInline(inline))"
        case .quote(let inline), .heading(_, let inline), .paragraph(let inline):
            projectInline(inline)
        case .rule: "---"
        }
    }
    return lines.joined(separator: "\n")
}

/// Inline markdown → plain text. Links keep their text and URL (`text (url)`;
/// empty text keeps the URL alone, empty url the text alone); code spans keep
/// their contents verbatim. Emphasis strips *only matched* pairs — and link
/// targets and code spans take no part in the matching, so a URL's `*` and a
/// code span's contents survive; nested pairs close inner-first.
private func projectInline(_ text: String) -> String {
    var out = ""
    var i = text.startIndex

    while i < text.endIndex {
        let ch = text[i]

        if ch == "*" {
            // A run of stars: one opens italic, two open bold. An unmatched
            // run is text.
            var runEnd = i
            var runLength = 0
            while runEnd < text.endIndex, text[runEnd] == "*" {
                runLength += 1
                runEnd = text.index(after: runEnd)
            }
            let openerLength = runLength >= 2 ? 2 : 1
            if let span = emphasisSpan(
                from: runEnd, openerLength: openerLength, in: Substring(text)) {
                out += projectInline(span.content)
                i = span.end
            } else {
                out += String(text[i..<runEnd])
                i = runEnd
            }
            continue
        }

        if ch == "[" {
            // A link, if this brackets one: `[text](url)`.
            if let closeBracket = text[i...].firstIndex(of: "]"),
               text.index(after: closeBracket) < text.endIndex,
               text[text.index(after: closeBracket)] == "(",
               let closeParen = text[text.index(after: closeBracket)...].firstIndex(of: ")") {
                let linkText = projectInline(String(text[text.index(after: i)..<closeBracket]))
                let url = String(
                    text[text.index(after: text.index(after: closeBracket))..<closeParen])
                if linkText.isEmpty { out += url }
                else if url.isEmpty { out += linkText }
                else { out += "\(linkText) (\(url))" }
                i = text.index(after: closeParen)
            } else {
                out += "["
                i = text.index(after: i)
            }
            continue
        }

        if ch == "`" {
            // A code span keeps its contents verbatim — an unmatched backtick
            // is text, not markup.
            if let close = text[text.index(after: i)...].firstIndex(of: "`") {
                out += text[text.index(after: i)..<close]
                i = text.index(after: close)
            } else {
                out += "`"
                i = text.index(after: i)
            }
            continue
        }

        out.append(ch)
        i = text.index(after: i)
    }
    return out
}

/// The content and the end of an emphasis span opened by a star run of at
/// least `openerLength`: its closer is a run of at least `openerLength`
/// stars, found past link targets and code spans — neither takes part in the
/// matching — with a nested lone-`*` italic closing inner-first.
private func emphasisSpan(
    from start: String.Index, openerLength: Int, in text: Substring
) -> (content: String, end: String.Index)? {
    var i = start
    while i < text.endIndex {
        let ch = text[i]

        if ch == "*" {
            var runEnd = i
            var runLength = 0
            while runEnd < text.endIndex, text[runEnd] == "*" {
                runLength += 1
                runEnd = text.index(after: runEnd)
            }
            if runLength >= openerLength {
                let end = text.index(i, offsetBy: openerLength, limitedBy: text.endIndex)!
                return (String(text[start..<i]), end)
            }
            // A shorter run inside a bold search is a nested italic: skip
            // its whole span when it closes, else step over the stars.
            if let nested = emphasisSpan(from: runEnd, openerLength: 1, in: text) {
                i = nested.end
            } else {
                i = runEnd
            }
            continue
        }

        if ch == "`" {
            guard let close = text[text.index(after: i)...].firstIndex(of: "`") else { return nil }
            i = text.index(after: close)
            continue
        }

        if ch == "[" {
            if let closeBracket = text[i...].firstIndex(of: "]"),
               text.index(after: closeBracket) < text.endIndex,
               text[text.index(after: closeBracket)] == "(",
               let closeParen = text[text.index(after: closeBracket)...].firstIndex(of: ")") {
                i = text.index(after: closeParen)
            } else {
                i = text.index(after: i)
            }
            continue
        }

        i = text.index(after: i)
    }
    return nil
}
