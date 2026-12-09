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
/// empty text keeps the URL alone, empty url the text alone); code spans and
/// emphasis strip *only their matched delimiters* — paired backticks, paired
/// `**`, paired `*` — so a URL's `*` and a code span's contents survive.
private func projectInline(_ text: String) -> String {
    var out = ""
    var rest = Substring(text)

    while let special = rest.firstIndex(where: { "[`*".contains($0) }) {
        out += rest[rest.startIndex..<special]
        let ch = rest[special]
        // `**` is one delimiter, counted as a pair — never as two lone `*`.
        let doubleStar = ch == "*"
            && rest.index(after: special) < rest.endIndex
            && rest[rest.index(after: special)] == "*"
        let afterOpener = rest.index(special, offsetBy: doubleStar ? 2 : 1)
        // A trailing delimiter with nothing after it is text, not markup.
        if afterOpener == rest.endIndex {
            out += rest[special..<afterOpener]
            rest = rest[afterOpener...]
            continue
        }

        switch ch {
        case "[":
            // A link, if this brackets one: `[text](url)`.
            let body = rest[afterOpener...]
            if let closeBracket = body.firstIndex(of: "]"),
               body.index(after: closeBracket) < body.endIndex,
               body[body.index(after: closeBracket)] == "(",
               let closeParen = body[body.index(after: closeBracket)...].firstIndex(of: ")") {
                let openParen = body.index(after: closeBracket)
                let linkText = projectInline(String(body[body.startIndex..<closeBracket]))
                let url = String(body[body.index(after: openParen)..<closeParen])
                if linkText.isEmpty { out += url }
                else if url.isEmpty { out += linkText }
                else { out += "\(linkText) (\(url))" }
                rest = body[body.index(after: closeParen)...]
            } else {
                out += "["
                rest = body
            }

        case "`":
            // A code span keeps its contents verbatim — an unmatched backtick
            // is text, not markup.
            let body = rest[afterOpener...]
            if let close = body.firstIndex(of: "`") {
                out += body[body.startIndex..<close]
                rest = body[body.index(after: close)...]
            } else {
                out += "`"
                rest = body
            }

        default:
            // `**` pairs before a single `*`; the content between the pair
            // projects like any other inline. An unmatched opener is text.
            let opener = doubleStar ? "**" : "*"
            if let close = rest.range(of: opener, range: afterOpener..<rest.endIndex) {
                out += projectInline(String(rest[afterOpener..<close.lowerBound]))
                rest = rest[close.upperBound...]
            } else {
                out += opener
                rest = rest[afterOpener...]
            }
        }
    }
    out += rest
    return out
}
