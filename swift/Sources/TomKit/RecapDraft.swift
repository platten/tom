import Foundation

// The recap email's assembly (spec §1). TOM owns the headings ("Roses",
// "Thorns", "Help Needed") and their order, and the fields project through
// the same block parser the viewer renders with, so the raw and polished
// paths cannot drift. The email's body renders to HTML (`recapHTML`) — the
// mail client receives the writer's formatting, not its markers — while the
// pasteboard keeps the plain projection (`recapBody`) for Copy Recap. One
// tokenizer feeds both: `inlineRuns` below is the single token walk, so the
// two projections cannot drift from each other or from the parser. The one
// deliberate asymmetry is the base Copy contract: star delimiters strip in
// the plain projection, underscore ones stay literal — so the shared walk
// styles `_`/`__` in HTML and the plain projection re-emits them as their
// literal text. Other Notes is structurally out: the recap is about the
// meeting's outcomes, not its transcript.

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
/// The body is HTML — `recapHTML`'s fragment, what the mail client renders —
/// while `recapBody`'s plain projection is Copy Recap's pasteboard content.
public struct RecapDraft: Equatable, Sendable {
    public var subject: String
    public var body: String
}

/// The plain projection of the three fields: TOM's headings over the
/// projected fields, empty sections omitted, sections separated by a blank
/// line. Copy Recap's pasteboard content — the email's body is `recapHTML`.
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
/// (trimmed-empty counts as blank — the viewer's email row answers with
/// its in-body reason on it instead of painting the two buttons).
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
        body: recapHTML(roses: roses, thorns: thorns, helpNeeded: helpNeeded)
    )
}

// MARK: - The projection

/// Markdown → plain text, block by block. Reuses `parseMarkdownBlocks` so
/// the projection cannot drift from what the viewer renders. Block
/// separation survives: two paragraph blocks side by side can only have
/// come from a blank line in the source — consecutive non-blank lines
/// merge into one paragraph — so the break between them is the writer's
/// paragraph break and projects as one; every other adjacency is a line
/// break.
private func projectMarkdown(_ text: String) -> String {
    let blocks = parseMarkdownBlocks(text)
    var lines: [String] = []
    for (index, block) in blocks.enumerated() {
        if index > 0, case .paragraph = block, case .paragraph = blocks[index - 1] {
            lines.append("")
        }
        switch block {
        case .unorderedItem(let inline): lines.append("- \(projectInline(inline))")
        case .orderedItem(let number, let inline): lines.append("\(number). \(projectInline(inline))")
        case .quote(let inline), .heading(_, let inline), .paragraph(let inline):
            lines.append(projectInline(inline))
        case .rule: lines.append("---")
        }
    }
    return lines.joined(separator: "\n")
}

/// Inline markdown → plain text: the runs' text, a link's target written
/// once after its display (`text (url)`). The styling flags ride along for
/// the HTML projection; this one drops them — the markers strip. The one
/// exception is the base Copy contract's asymmetry: star delimiters strip,
/// underscore ones stay literal, so the shared walk consumed `_`/`__` for
/// the HTML's benefit and this projection re-emits them at the
/// underscore-emphasis span boundaries.
private func projectInline(_ text: String) -> String {
    var out = ""
    var prevStrongUnder = false
    var prevEmphasisUnder = false
    for run in inlineRuns(text) {
        if run.strongByUnderscore != prevStrongUnder {
            if prevStrongUnder { out += "__" }
            if run.strongByUnderscore { out += "__" }
        }
        if run.emphasisByUnderscore != prevEmphasisUnder {
            if prevEmphasisUnder { out += "_" }
            if run.emphasisByUnderscore { out += "_" }
        }
        out += run.text
        if run.closesLink, let url = run.url {
            out += " (\(url))"
        }
        prevStrongUnder = run.strongByUnderscore
        prevEmphasisUnder = run.emphasisByUnderscore
    }
    if prevStrongUnder { out += "__" }
    if prevEmphasisUnder { out += "_" }
    return out
}

// MARK: - The one token walk

/// One styled run of inline markdown's output: its text and the styling it
/// sits in. Both projections consume runs — the plain one concatenates the
/// text (a link's target written once after its display), the HTML one
/// wraps each run in its tags — so the flanked-run pairing has one home and
/// the two projections cannot drift.
struct InlineRun {
    var text: String
    var strong: Bool
    var emphasis: Bool
    /// A code span's verbatim content.
    var code: Bool
    /// Non-nil on a link's display runs: the target both projections
    /// render (`text (url)` / `<a href>`).
    var url: String?
    /// The last run of a link's display — the plain projection writes the
    /// target after it, once per link.
    var closesLink: Bool
    /// The link a run's display belongs to: one identity per parsed link, so
    /// the HTML projection emits one anchor per link however its label is
    /// styled, and never merges two adjacent links (same URL or not). Nil
    /// outside a link's display.
    var linkID: Int?
    /// Whether this run's bold came from `_`/`__` delimiters rather than
    /// `*`/`**`. The two projections render an underscore-delimited span
    /// differently — the plain one keeps the underscores literal (the base
    /// Copy contract strips only star delimiters), the HTML styles it — so
    /// the run records the origin. Star-originated or unstyled: false.
    var strongByUnderscore: Bool = false
    /// Whether this run's italic came from `_` rather than `*`. Ditto.
    var emphasisByUnderscore: Bool = false
}

/// Inline markdown → styled runs: the one token walk. Tokenizes, pairs the
/// flanked delimiter runs, and builds one run per styled span. A link's
/// text is parsed recursively and inherits the surrounding emphasis; code
/// spans are verbatim; an empty link display keeps the URL alone and an
/// empty target the text alone — the plain projection's degradations,
/// mirrored, so the drift guard holds by construction.
func inlineRuns(_ text: String) -> [InlineRun] {
    let tokens = tokenizeInline(text)
    let pairs = pairDelimiters(tokens)

    // Per-token spending, by role: a delimiter run spends its leftmost
    // characters as a closer's and its rightmost as an opener's; the
    // leftover characters are text (the old `removed` counts, by role).
    var openedAs = [Int](repeating: 0, count: tokens.count)
    var closedAs = [Int](repeating: 0, count: tokens.count)
    var opensAt: [[(length: Int, character: Character)]] = Array(repeating: [], count: tokens.count)
    var closesAt: [[(length: Int, character: Character)]] = Array(repeating: [], count: tokens.count)
    for (opener, closer, length, character) in pairs {
        openedAs[opener] += length
        closedAs[closer] += length
        opensAt[opener].append((length: length, character: character))
        closesAt[closer].append((length: length, character: character))
    }

    // The pairing walk's stack discipline nests every pair, so the active
    // lengths reconstruct each run's emphasis: a token's own closes apply
    // before its content, its opens after — a run that closes one pair and
    // opens another keeps its leftover characters between the two, as text.
    var runs: [InlineRun] = []
    var nextLinkID = 0
    var active: [(length: Int, character: Character)] = []
    for (i, token) in tokens.enumerated() {
        for _ in closesAt[i] { active.removeLast() }
        let strong = active.contains { $0.length == 2 }
        let emphasis = active.contains { $0.length == 1 }
        // The delimiter character behind each emphasis: the plain
        // projection's base contract strips star delimiters and keeps
        // underscore ones literal, so a run records whether its bold/italic
        // came from `_` (the HTML styles both characters alike).
        let strongByUnderscore = active.contains { $0.length == 2 && $0.character == "_" }
        let emphasisByUnderscore = active.contains { $0.length == 1 && $0.character == "_" }
        switch token {
        case .text(let s):
            runs.append(InlineRun(
                text: s, strong: strong, emphasis: emphasis,
                code: false, url: nil, closesLink: false,
                strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore))
        case .code(let s):
            runs.append(InlineRun(
                text: s, strong: strong, emphasis: emphasis,
                code: true, url: nil, closesLink: false,
                strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore))
        case .delimiter(let character, let count, _, _):
            let leftover = count - openedAs[i] - closedAs[i]
            if leftover > 0 {
                runs.append(InlineRun(
                    text: String(repeating: character, count: leftover),
                    strong: strong, emphasis: emphasis,
                    code: false, url: nil, closesLink: false,
                    strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore))
            }
        case .link(let linkText, let url):
            let id = nextLinkID
            nextLinkID += 1
            let inner = inlineRuns(linkText)
            if url.isEmpty {
                runs.append(contentsOf: inner.map {
                    inheriting($0, strong: strong, emphasis: emphasis,
                               strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore)
                })
            } else if inner.allSatisfy({ $0.text.isEmpty }) {
                // An empty display keeps the URL alone.
                runs.append(InlineRun(
                    text: url, strong: strong, emphasis: emphasis,
                    code: false, url: nil, closesLink: false, linkID: nil,
                    strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore))
            } else {
                for run in inner {
                    var display = inheriting(run, strong: strong, emphasis: emphasis,
                                             strongByUnderscore: strongByUnderscore, emphasisByUnderscore: emphasisByUnderscore)
                    display.url = url
                    display.linkID = id
                    runs.append(display)
                }
                runs[runs.count - 1].closesLink = true
            }
        }
        // Open order is the closers' reverse. A shared `***` opener splits
        // into its units and the closers spend them in the order they meet;
        // the unit that closes last is the outermost tag, so the widths go
        // on the stack outermost-first (the pair formation order reversed)
        // and each closer pops the innermost it meets — the tail keeps the
        // styling the still-open units carry, the way CommonMark nests.
        for entry in opensAt[i].reversed() { active.append(entry) }
    }
    return runs
}

/// The surrounding emphasis a link's display runs inherit: the recursion
/// parses the display on its own, so the outer styling is folded back in
/// here — `*see [docs](url)*` styles the link too — including the delimiter
/// origin the plain projection's underscore rule keys on.
private func inheriting(
    _ run: InlineRun, strong: Bool, emphasis: Bool,
    strongByUnderscore: Bool, emphasisByUnderscore: Bool
) -> InlineRun {
    var run = run
    if strong, !run.strong { run.strongByUnderscore = strongByUnderscore }
    run.strong = run.strong || strong
    if emphasis, !run.emphasis { run.emphasisByUnderscore = emphasisByUnderscore }
    run.emphasis = run.emphasis || emphasis
    return run
}

/// Pairs the flanked delimiter runs on a stack — inner pairs close
/// inner-first, only like characters pair (`*` with `*`, `_` pairs `_`),
/// and a run that opens or closes nothing is text. Each pair carries the
/// `length` both sides spend (1 italic, 2 bold) and the delimiter's
/// `character`: the plain projection strips star delimiters and keeps
/// underscore ones literal, the HTML one styles both. A shared `***` can
/// close either first; unspent characters stay text.
private func pairDelimiters(_ tokens: [InlineToken]) -> [(opener: Int, closer: Int, length: Int, character: Character)] {
    var pairs: [(opener: Int, closer: Int, length: Int, character: Character)] = []
    var stack: [(token: Int, length: Int, character: Character)] = []
    for (i, token) in tokens.enumerated() {
        guard case .delimiter(let character, let count, let canOpen, let canClose) = token else { continue }
        var remaining = count
        if canClose {
            while remaining > 0, let top = stack.last {
                // A closer only spends an opener of its own character.
                guard top.character == character else { break }
                let length = min(remaining, top.length, 2)
                // A lone closer cannot split a bold-only opener.
                if length == 1, top.length.isMultiple(of: 2) { break }
                stack.removeLast()
                pairs.append((opener: top.token, closer: i, length: length, character: character))
                remaining -= length
                if top.length > length {
                    stack.append((token: top.token, length: top.length - length, character: character))
                }
            }
        }
        if remaining > 0, canOpen {
            stack.append((token: i, length: remaining, character: character))
        }
    }
    return pairs
}

/// One piece of inline markdown: text, a code span's verbatim content, a
/// link (its text is inline markdown of its own), or a run of `*`/`_`
/// delimiters with whether it flanks openable/closable position.
private enum InlineToken {
    case text(String)
    case code(String)
    case link(text: String, url: String)
    case delimiter(character: Character, count: Int, canOpen: Bool, canClose: Bool)
}

/// Splits inline markdown into tokens. A code span runs to the next
/// backtick (an unmatched one is text); a link's target runs to its
/// *matching* `)`, parens included; a delimiter run is every consecutive
/// `*` or `_`, flagged by its flanking — openable when a non-space
/// non-punctuation follows (or a boundary does), closable on the mirror.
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

        if ch == "`" {
            // A run of three or more backticks is a fence's marker, not a
            // code span's delimiter: the subset has no fenced code, so the
            // run passes through as text — the plan's literal fallback for
            // fences, the same degradation a table row takes.
            var runEnd = i
            while runEnd < chars.count, chars[runEnd] == "`" { runEnd += 1 }
            if runEnd - i >= 3 {
                plain.append(contentsOf: chars[i..<runEnd])
                i = runEnd
                continue
            }
            if let close = chars[(i + 1)...].firstIndex(of: "`") {
                flush()
                tokens.append(.code(String(chars[(i + 1)..<close])))
                i = close + 1
                continue
            }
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

        if ch == "*" || ch == "_" {
            var runEnd = i
            while runEnd < chars.count, chars[runEnd] == ch { runEnd += 1 }
            flush()
            let prev = i > 0 ? chars[i - 1] : nil
            let next = runEnd < chars.count ? chars[runEnd] : nil
            tokens.append(.delimiter(
                character: ch,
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
