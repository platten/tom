import Foundation

// The recap email uses the meeting’s saved headings and order. Fields project through
// the same block parser the viewer renders with, so the raw and polished
// paths cannot drift. The email's body renders to HTML (`recapHTML`) — the
// mail client receives the writer's formatting, not its markers — while the
// pasteboard keeps the plain projection (`recapBody`) for Copy Recap. One
// tokenizer feeds both: `tokenizeInline` + `pairDelimiters` below are the
// single token walk — the plain projection emits the tokens' source under
// the base Copy contract (paired star delimiters and code backticks strip,
// every `_` stays literal, links become `text (url)`), the HTML projection
// builds styled runs from the same tokens. The one deliberate asymmetry:
// underscores style in the HTML and stay literal in the plain projection.
// Only fields that opted in on the saved meeting reach either projection.

/// The ordered, email-eligible fields used by recap and wording cleanup.
public struct RecapSections: Codable, Equatable, Sendable {
    public let fields: [MeetingField]

    public init(fields: [MeetingField]) {
        self.fields = fields.filter(\.email)
    }

    public init(roses: String, thorns: String, helpNeeded: String) {
        self.init(fields: [
            MeetingField(key: "roses", label: "Roses", email: true, value: roses),
            MeetingField(key: "thorns", label: "Thorns", email: true, value: thorns),
            MeetingField(key: "help_needed", label: "Help Needed", email: true, value: helpNeeded),
        ])
    }

    private enum CodingKeys: String, CodingKey { case fields }
    private enum LegacyKeys: String, CodingKey { case roses, thorns, helpNeeded }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.fields) {
            self.init(fields: try container.decode([MeetingField].self, forKey: .fields))
        } else {
            // The debug hook still accepts the UI suite's original payload.
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            self.init(roses: try legacy.decode(String.self, forKey: .roses),
                      thorns: try legacy.decode(String.self, forKey: .thorns),
                      helpNeeded: try legacy.decode(String.self, forKey: .helpNeeded))
        }
    }

    var nonblank: [(label: String, value: String)] {
        fields.compactMap { field in
            let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : (field.label, value)
        }
    }

    public var hasContent: Bool { !nonblank.isEmpty }
}

/// The email draft: subject and body, both pinned sentences the compose hand-off pre-fills.
/// The body is HTML — `recapHTML`'s fragment, what the mail client renders —
/// while `recapBody`'s plain projection is Copy Recap's pasteboard content.
public struct RecapDraft: Equatable, Sendable {
    public var subject: String
    public var body: String
}

/// Copy Recap's plain projection; the email body is `recapHTML`.
public func recapBody(fields: [MeetingField]) -> String {
    RecapSections(fields: fields).nonblank.map { $0.label + "\n" + projectMarkdown($0.value) }
        .joined(separator: "\n\n")
}

public func recapBody(roses: String, thorns: String, helpNeeded: String) -> String {
    recapBody(fields: RecapSections(roses: roses, thorns: thorns, helpNeeded: helpNeeded).fields)
}

/// A draft exists only when an opted-in field carries words.
public func makeRecapDraft(fields: [MeetingField], personName: String, occurredAt: Date) -> RecapDraft? {
    let sections = RecapSections(fields: fields)
    guard sections.hasContent else { return nil }
    return RecapDraft(
        subject: "Recap: 1:1 with \(personName) — \(ymd(occurredAt))",
        body: recapHTML(sections: sections)
    )
}

public func makeRecapDraft(
    roses: String, thorns: String, helpNeeded: String,
    personName: String, occurredAt: Date
) -> RecapDraft? {
    makeRecapDraft(fields: RecapSections(roses: roses, thorns: thorns, helpNeeded: helpNeeded).fields,
                   personName: personName, occurredAt: occurredAt)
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

/// Inline markdown → plain text: the source's own text under the base Copy
/// contract — paired star delimiters and code-span backticks strip,
/// everything else (including every `_`, paired or not) stays verbatim, and
/// a link's target is written once after its display (`text (url)`). This
/// walks the same tokens the HTML projection's runs are built from and emits
/// each token's source, so parity with the base is structural: there are no
/// style booleans to re-derive markers from, and a marker that lived inside
/// a link label or beside an unmatched delimiter stays where the source
/// put it.
private func projectInline(_ text: String) -> String {
    let tokens = tokenizeInline(text)
    let pairs = pairDelimiters(tokens)
    var openedAs = [Int](repeating: 0, count: tokens.count)
    var closedAs = [Int](repeating: 0, count: tokens.count)
    for (opener, closer, length, _) in pairs {
        openedAs[opener] += length
        closedAs[closer] += length
    }
    var out = ""
    for (i, token) in tokens.enumerated() {
        switch token {
        case .text(let s), .code(let s):
            out += s
        case .delimiter(let character, let count, _, _):
            // Underscores are always literal; a star's paired characters
            // strip, its unpaired leftovers stay text.
            if character == "_" {
                out += String(repeating: character, count: count)
            } else {
                let leftover = count - openedAs[i] - closedAs[i]
                if leftover > 0 { out += String(repeating: character, count: leftover) }
            }
        case .link(let linkText, let url):
            let display = projectInline(linkText)
            if url.isEmpty {
                out += display
            } else if display.isEmpty {
                out += url
            } else {
                out += display + " (\(url))"
            }
        }
    }
    return out
}

// MARK: - The one token walk

/// One styled run of inline markdown's output: its text and the styling it
/// sits in. The HTML projection consumes runs and wraps each in its tags —
/// so the flanked-run pairing has one home and the two projections cannot
/// drift. The plain projection reads the same tokens' source instead (see
/// `projectInline`).
struct InlineRun {
    var text: String
    /// A code span's verbatim content.
    var code: Bool
    /// The code span's identity: each code span gets its own id from the
    /// same allocator as the emphasis pairs, so a label's code span never
    /// matches an outer code span's open tag across an anchor boundary.
    /// Nil on non-code runs.
    var codeID: Int? = nil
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
    /// The emphasis spans this run sits in, outermost first — each the pair
    /// that opened it: its `id` (the pair's identity, unique across one
    /// parse, a link label's recursion included), the width (2 bold, 1
    /// italic), and the character that opened it. The HTML projection orders
    /// `<strong>`/`<em>` by the spans and matches open tags to wanted ones by
    /// `id`, never by tag name — so the source's nesting survives the anchor
    /// (a style spanning a link stays open across it, a label's internal
    /// style nests inside) and a label's new `<em>` is never mistaken for
    /// the outer span's. Style booleans alone cannot say which span is
    /// outside, nor which `<em>` is which.
    var emphasisSpans: [(id: Int, length: Int, character: Character)] = []
}

/// Inline markdown → styled runs: the one token walk. Tokenizes, pairs the
/// flanked delimiter runs, and builds one run per styled span. A link's
/// text is parsed recursively and inherits the surrounding emphasis; code
/// spans are verbatim; an empty link display keeps the URL alone and an
/// empty target the text alone — the plain projection's degradations,
/// mirrored, so the drift guard holds by construction. `nextID` is the ONE
/// id allocator, shared across the whole recursion: every emphasis pair and
/// every code span draws its identity from it, so no two spans — sibling
/// link labels included — ever share an id.
func inlineRuns(_ text: String) -> [InlineRun] {
    var nextID = 0
    return inlineRuns(text, nextID: &nextID)
}

private func inlineRuns(_ text: String, nextID: inout Int) -> [InlineRun] {
    let tokens = tokenizeInline(text)
    let pairs = pairDelimiters(tokens)

    // Per-token spending, by role: a delimiter run spends its leftmost
    // characters as a closer's and its rightmost as an opener's; the
    // leftover characters are text (the old `removed` counts, by role).
    // Each open pair also draws its id from the shared allocator — the
    // pair's identity in this parse — so the runs can say WHICH span they
    // sit in, not just what it looks like.
    var openedAs = [Int](repeating: 0, count: tokens.count)
    var closedAs = [Int](repeating: 0, count: tokens.count)
    var opensAt: [[(id: Int, length: Int, character: Character)]] = Array(repeating: [], count: tokens.count)
    var closesAt: [[(length: Int, character: Character)]] = Array(repeating: [], count: tokens.count)
    for pair in pairs {
        let (opener, closer, length, character) = pair
        let id = nextID
        nextID += 1
        openedAs[opener] += length
        closedAs[closer] += length
        opensAt[opener].append((id: id, length: length, character: character))
        closesAt[closer].append((length: length, character: character))
    }

    // The pairing walk's stack discipline nests every pair, so the active
    // stack reconstructs each run's emphasis: a token's own closes apply
    // before its content, its opens after — a run that closes one pair and
    // opens another keeps its leftover characters between the two, as text.
    // Each run snapshots the stack as its `emphasisSpans`, outermost first,
    // ids and all: the HTML projection's tag order and its open-tag matching
    // read the ids, so the source's nesting and identity survive the anchor
    // (a spanning style stays open, a label's internal style nests inside,
    // and a label's look-alike span never matches the outer one).
    var runs: [InlineRun] = []
    var nextLinkID = 0
    var active: [(id: Int, length: Int, character: Character)] = []
    for (i, token) in tokens.enumerated() {
        for _ in closesAt[i] { active.removeLast() }
        let emphasisSpans = active
        switch token {
        case .text(let s):
            runs.append(InlineRun(
                text: s, code: false, url: nil, closesLink: false,
                emphasisSpans: emphasisSpans))
        case .code(let s):
            let codeID = nextID
            nextID += 1
            runs.append(InlineRun(
                text: s, code: true, codeID: codeID, url: nil, closesLink: false,
                emphasisSpans: emphasisSpans))
        case .delimiter(let character, let count, _, _):
            let leftover = count - openedAs[i] - closedAs[i]
            if leftover > 0 {
                runs.append(InlineRun(
                    text: String(repeating: character, count: leftover),
                    code: false, url: nil, closesLink: false,
                    emphasisSpans: emphasisSpans))
            }
        case .link(let linkText, let url):
            let id = nextLinkID
            nextLinkID += 1
            let inner = inlineRuns(linkText, nextID: &nextID)
            if url.isEmpty {
                runs.append(contentsOf: inner.map { inheriting($0, outerSpans: active) })
            } else if inner.allSatisfy({ $0.text.isEmpty }) {
                // An empty display keeps the URL alone.
                runs.append(InlineRun(
                    text: url, code: false, url: nil, closesLink: false,
                    linkID: nil, emphasisSpans: active))
            } else {
                for run in inner {
                    var display = inheriting(run, outerSpans: active)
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
/// parses the display on its own, so the outer spans are folded back in
/// ahead of the display's own — outermost first — `*see [docs](url)*`
/// styles the link too, and a label's internal styling nests inside.
private func inheriting(
    _ run: InlineRun, outerSpans: [(id: Int, length: Int, character: Character)]
) -> InlineRun {
    var run = run
    run.emphasisSpans = outerSpans + run.emphasisSpans
    return run
}

/// Pairs the flanked delimiter runs on a stack — inner pairs close
/// inner-first, only like characters pair (`*` with `*`, `_` pairs `_`),
/// and a run that opens or closes nothing is text. A closer reaches past
/// openers of other characters to the nearest like-character opener, so an
/// unmatched `_` opener never blocks a later `*` closer from its `*`
/// (`*one _two*` emphasizes). That reach can also pair an underscore span
/// that CROSSES a star span (`**a _b** c_`), and a crossing pair would make
/// the walk's stack pop in the wrong order — so a crossing underscore pair
/// is rejected: its underscores stay literal in both projections (Copy keeps
/// every `_` literal anyway; the HTML renders them as text), and the star
/// pairs — Copy's contract — survive untouched. Like-character pairs always
/// nest (a closer takes the nearest opener of its own character), so a
/// crossing pair is always one star and one underscore, and after the filter
/// no two kept pairs cross: the walk's stack discipline nests every pair.
/// Each pair carries the `length` both sides spend (1 italic, 2 bold) and
/// the delimiter's `character`. A shared `***` can close either first;
/// unspent characters stay text.
private func pairDelimiters(_ tokens: [InlineToken]) -> [(opener: Int, closer: Int, length: Int, character: Character)] {
    var pairs: [(opener: Int, closer: Int, length: Int, character: Character)] = []
    var stack: [(token: Int, length: Int, character: Character)] = []
    for (i, token) in tokens.enumerated() {
        guard case .delimiter(let character, let count, let canOpen, let canClose) = token else { continue }
        var remaining = count
        if canClose {
            while remaining > 0,
                  let matchIndex = stack.lastIndex(where: { $0.character == character }) {
                let top = stack[matchIndex]
                let length = min(remaining, top.length, 2)
                // A lone closer cannot split a bold-only opener.
                if length == 1, top.length.isMultiple(of: 2) { break }
                if top.length > length {
                    // A partly spent opener stays on the stack, reduced.
                    stack[matchIndex] = (token: top.token, length: top.length - length, character: character)
                } else {
                    stack.remove(at: matchIndex)
                }
                pairs.append((opener: top.token, closer: i, length: length, character: character))
                remaining -= length
            }
        }
        if remaining > 0, canOpen {
            stack.append((token: i, length: remaining, character: character))
        }
    }
    // Reject the crossing pairs: an underscore pair that strictly crosses a
    // star pair loses (both projections keep its underscores literal); the
    // star pairs are never the rejected side, so Copy's star stripping is
    // untouched by the filter. Only star pairs can be a crossing pair's
    // other side (like-character pairs always nest), so the scan considers
    // stars only — underscore-only input has nothing to reject.
    let stars = pairs.filter { $0.character != "_" }
    guard !stars.isEmpty else { return pairs }
    return pairs.filter { candidate in
        guard candidate.character == "_" else { return true }
        return !stars.contains { other in
            (candidate.opener < other.opener && other.opener < candidate.closer
                    && candidate.closer < other.closer)
                || (other.opener < candidate.opener && candidate.opener < other.closer
                    && other.closer < candidate.closer)
        }
    }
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
/// The one exception is CommonMark's intraword `_` exemption: a `_`
/// between two word characters is neither (an intraword `*` still flanks).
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
            let leftFlanking = next.map { !$0.isWhitespace && (!isPunctuationish($0) || (prev.map { $0.isWhitespace || isPunctuationish($0) } ?? true)) } ?? false
            let rightFlanking = prev.map { !$0.isWhitespace && (!isPunctuationish($0) || (next.map { $0.isWhitespace || isPunctuationish($0) } ?? true)) } ?? false
            // CommonMark's intraword exemption: a `_` between two word
            // characters neither opens nor closes emphasis, so
            // `snake_case` stays literal in both projections. Stars keep
            // the plain flanking rule — an intraword `*` still styles
            // (TOM's contract).
            func isWordChar(_ c: Character?) -> Bool {
                guard let c else { return false }
                return !c.isWhitespace && !isPunctuationish(c)
            }
            let intrawordUnderscore = ch == "_" && isWordChar(prev) && isWordChar(next)
            tokens.append(.delimiter(
                character: ch,
                count: runEnd - i,
                canOpen: !intrawordUnderscore && leftFlanking,
                canClose: !intrawordUnderscore && rightFlanking))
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
