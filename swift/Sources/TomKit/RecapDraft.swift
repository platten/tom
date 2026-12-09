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

private let linkPattern = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)]*)\)"#)

/// Inline markdown → plain text: a link keeps its text and URL (`text (url)`;
/// empty text keeps the URL alone, empty url the text alone), then emphasis
/// and code markers strip.
private func projectInline(_ text: String) -> String {
    let ns = text as NSString
    let matches = linkPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
    var projected = text
    // Replace back-to-front so earlier match ranges stay valid.
    for match in matches.reversed() {
        guard let textRange = Range(match.range(at: 1), in: text),
              let urlRange = Range(match.range(at: 2), in: text) else { continue }
        let linkText = String(text[textRange])
        let url = String(text[urlRange])
        let replacement: String
        if linkText.isEmpty { replacement = url }        // `[](url)` → the url alone
        else if url.isEmpty { replacement = linkText }   // `[text]()` → the text alone
        else { replacement = "\(linkText) (\(url))" }
        projected = (projected as NSString).replacingCharacters(in: match.range, with: replacement)
    }
    return projected
        .replacingOccurrences(of: "**", with: "")
        .replacingOccurrences(of: "*", with: "")
        .replacingOccurrences(of: "`", with: "")
}
