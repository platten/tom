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
/// their contents verbatim. Emphasis strips *only matched* delimiters: star
/// runs pair up on a stack — inner pairs close inner-first, and a run that
/// opens or closes nothing is text — while link targets and code spans are
/// verbatim zones no emphasis run ever sees, so a URL's `*` and a code
/// span's contents survive.
private func projectInline(_ text: String) -> String {
    let tokens = tokenizeInline(text)

    // Pair the star runs: a closer pops openers while they fit, consuming
    // stars from both. `removed[i]` counts token i's stars spent as
    // delimiters; an opener that never closes keeps its stars — text.
    var removed = [Int](repeating: 0, count: tokens.count)
    var stack: [(token: Int, length: Int)] = []
    for (i, token) in tokens.enumerated() {
        guard case .stars(let count, let canOpen, let canClose) = token else { continue }
        var remaining = count
        if canClose {
            while remaining > 0, let top = stack.last, top.length <= remaining {
                stack.removeLast()
                removed[top.token] += top.length
                removed[i] += top.length
                remaining -= top.length
            }
        }
        if remaining > 0, canOpen {
            // A leftover run of three opens a bold and an italic; both close
            // together later, inner-first.
            while remaining > 0 {
                let length = min(remaining, 2)
                stack.append((token: i, length: length))
                remaining -= length
            }
        }
    }

    var out = ""
    for (i, token) in tokens.enumerated() {
        switch token {
        case .text(let s), .code(let s):
            out += s
        case .link(let linkText, let url):
            let projected = projectInline(linkText)
            if projected.isEmpty { out += url }
            else if url.isEmpty { out += projected }
            else { out += "\(projected) (\(url))" }
        case .stars(let count, _, _):
            out += String(repeating: "*", count: max(count - removed[i], 0))
        }
    }
    return out
}

/// One piece of inline markdown: text, a code span's verbatim content, a
/// link (its text is inline markdown of its own), or a run of stars with
/// whether it flanks openable/closable position.
private enum InlineToken {
    case text(String)
    case code(String)
    case link(text: String, url: String)
    case stars(count: Int, canOpen: Bool, canClose: Bool)
}

/// Splits inline markdown into tokens. A code span runs to the next
/// backtick (an unmatched one is text); a link's target runs to its
/// *matching* `)`, parens included; a star run is every consecutive `*`,
/// flagged by its flanking — openable when a non-space non-punctuation
/// follows (or a boundary does), closable on the mirror.
private func tokenizeInline(_ text: String) -> [InlineToken] {
    let chars = Array(text)
    var tokens: [InlineToken] = []
    var plain = ""
    func flush() {
        if !plain.isEmpty { tokens.append(.text(plain)); plain = "" }
    }

    var i = 0
    while i < chars.count {
        let ch = chars[i]

        if ch == "`", let close = chars[(i + 1)...].firstIndex(of: "`") {
            flush()
            tokens.append(.code(String(chars[(i + 1)..<close])))
            i = close + 1
            continue
        }

        if ch == "[",
           let closeBracket = chars[(i + 1)...].firstIndex(of: "]"),
           closeBracket + 1 < chars.count, chars[closeBracket + 1] == "(",
           let closeParen = matchingParen(chars, from: closeBracket + 2) {
            flush()
            tokens.append(.link(
                text: String(chars[(i + 1)..<closeBracket]),
                url: String(chars[(closeBracket + 2)..<closeParen])))
            i = closeParen + 1
            continue
        }

        if ch == "*" {
            var runEnd = i
            while runEnd < chars.count, chars[runEnd] == "*" { runEnd += 1 }
            flush()
            let prev = i > 0 ? chars[i - 1] : nil
            let next = runEnd < chars.count ? chars[runEnd] : nil
            tokens.append(.stars(
                count: runEnd - i,
                canOpen: next.map { !$0.isWhitespace && (!isPunctuationish($0) || prev.map { $0.isWhitespace || isPunctuationish($0) } ?? true) } ?? false,
                canClose: prev.map { !$0.isWhitespace && (!isPunctuationish($0) || next.map { $0.isWhitespace || isPunctuationish($0) } ?? true) } ?? false))
            i = runEnd
            continue
        }

        plain.append(ch)
        i += 1
    }
    flush()
    return tokens
}

/// The index of the `)` matching the `(` that opens a link target — depth
/// counted, so a URL may hold parens of its own.
private func matchingParen(_ chars: [Character], from start: Int) -> Int? {
    var depth = 0
    for i in start..<chars.count {
        if chars[i] == "(" { depth += 1 }
        else if chars[i] == ")" {
            if depth == 0 { return i }
            depth -= 1
        }
    }
    return nil
}

/// Punctuation for the flanking rules: anything that is not a letter, a
/// number, or whitespace.
private func isPunctuationish(_ ch: Character) -> Bool {
    !ch.isLetter && !ch.isNumber && !ch.isWhitespace
}
