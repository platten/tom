import Foundation

// The bounded markdown subset the meeting notes render with (spec §5).
// Foundation's `AttributedString(markdown:)` keeps inline formatting but
// loses block structure — no bullets, no heading levels — so the block
// split is hand-rolled here, views-free and pure, and each block's inline
// content stays raw for the renderer to parse. The subset is 1:1 notes,
// not documents: ATX headings, `-`/`*`/`+` and `1.`-style lists, `>`
// quotes, `---`-style rules, and paragraphs. Everything outside the
// subset degrades to paragraph *text* — nothing drops, nothing reorders,
// nothing panics. If the subset ever proves too small, swift-markdown is
// the escape hatch behind this same enum; the render side does not change.
//
// The live editor rides the same classification through
// `scanMarkdownLine`: one classifier decides what a line *is*, and the
// block parser and the editor read its answer from the same place — the
// editor adds source ranges (where the marker and the content sit on the
// untrimmed line), the parser keeps reading blocks. The predicates below
// still make every classification call on the trimmed line, so a line the
// parser calls a rule is a rule for the editor too.

/// One block of parsed markdown. `Equatable` so the suite can pin parses
/// as values; every payload is a `String`/`Int`, so it is `Sendable` too.
public enum MarkdownBlock: Equatable, Sendable {
    /// An ATX heading — `#` through `######` — with its inline content raw.
    case heading(level: Int, inline: String)
    /// An unordered list item (`-`, `*`, or `+`).
    case unorderedItem(inline: String)
    /// An ordered list item (`1.` or `1)`), keeping its number.
    case orderedItem(number: Int, inline: String)
    /// A blockquote line.
    case quote(inline: String)
    /// A run of plain text; consecutive lines merge into one paragraph,
    /// newline-joined — the blank line, not the line break, separates.
    case paragraph(inline: String)
    /// A thematic break (`---`, `***`, `___`, spaces allowed between).
    case rule
}

/// Splits markdown text into blocks, line-wise. Blank lines separate;
/// consecutive list markers group as one item per line; anything the
/// subset does not recognise is paragraph text, markers and all.
public func parseMarkdownBlocks(_ text: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []

    // A pending paragraph is written out whenever a block line, a blank
    // line, or the end of the text arrives.
    func flushParagraph() {
        guard !paragraph.isEmpty else { return }
        blocks.append(.paragraph(inline: paragraph.joined(separator: "\n")))
        paragraph = []
    }

    for rawLine in text.components(separatedBy: "\n") {
        let scan = scanMarkdownLine(rawLine)
        switch scan.kind {
        case .blank:
            flushParagraph()
        case .rule:
            flushParagraph()
            blocks.append(.rule)
        case .heading(let level):
            flushParagraph()
            blocks.append(.heading(level: level, inline: inlineContent(rawLine, scan)))
        case .unorderedItem:
            flushParagraph()
            blocks.append(.unorderedItem(inline: inlineContent(rawLine, scan)))
        case .orderedItem(let number):
            flushParagraph()
            blocks.append(.orderedItem(number: number, inline: inlineContent(rawLine, scan)))
        case .quote:
            flushParagraph()
            blocks.append(.quote(inline: inlineContent(rawLine, scan)))
        case .paragraph:
            paragraph.append(inlineContent(rawLine, scan))
        }
    }
    flushParagraph()
    return blocks
}

/// The scan's inline content as text — the trimmed slice the block carries.
private func inlineContent(_ line: String, _ scan: MarkdownLineScan) -> String {
    guard let content = scan.content else { return "" }
    return markdownLineSlice(line, content)
}

// MARK: - The source-aware line scan (the live editor's seam)

/// What one source line is, classified against the **untrimmed** line,
/// with where its pieces sit on that line. Every range is a UTF-16 code
/// unit offset relative to the line's own start — the AppKit boundary unit
/// — and always lands on a character boundary; `markdownLineSlice` cuts
/// them out. The classification itself is the block parser's: the same
/// predicates decide, so a line one consumer calls a rule is a rule for
/// the other.
public struct MarkdownLineScan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Whitespace-only (or empty): the paragraph separator.
        case blank
        /// A thematic break; the marker range spans its whole syntax.
        case rule
        /// An ATX heading; the marker range spans its hashes.
        case heading(level: Int)
        /// An unordered item; the marker range spans its marker character.
        case unorderedItem(marker: Character)
        /// An ordered item; the marker range spans the number and closer.
        case orderedItem(number: Int)
        /// A blockquote line; the marker range spans the `>`.
        case quote
        /// Anything else — paragraph text, markers and all.
        case paragraph
    }

    public var kind: Kind
    /// The line's leading whitespace (spaces and tabs — the trimming set).
    /// Nil for blank lines; empty for an unindented line.
    public var indent: Range<Int>?
    /// The block's marker syntax on the untrimmed line. Nil for blank and
    /// paragraph lines.
    public var marker: Range<Int>?
    /// The inline content, trimmed both ends. Nil for blank and rule lines;
    /// an empty range where a bare marker's content would sit (`-`, `1.`,
    /// `# `). For paragraph lines, the whole trimmed line.
    public var content: Range<Int>?

    public init(
        kind: Kind, indent: Range<Int>?, marker: Range<Int>?, content: Range<Int>?
    ) {
        self.kind = kind
        self.indent = indent
        self.marker = marker
        self.content = content
    }
}

/// Classifies one source line against its untrimmed text: the block parser's
/// own predicates decide the kind, and the scan locates the indent, the
/// marker syntax, and the trimmed content around that decision. Trailing
/// and leading spaces and tabs sit outside `marker` and `content`, exactly
/// as the trimming the parser has always done puts them.
public func scanMarkdownLine(_ line: String) -> MarkdownLineScan {
    let chars = Array(line)
    let count = chars.count

    // The UTF-16 offset of every character boundary, plus the end sentinel —
    // the ranges below index into this, never into `chars` directly.
    var boundaries: [Int] = []
    boundaries.reserveCapacity(count + 1)
    var utf16 = 0
    for character in chars {
        boundaries.append(utf16)
        utf16 += String(character).utf16.count
    }
    boundaries.append(utf16)

    func range(_ from: Int, _ to: Int) -> Range<Int> {
        Range(uncheckedBounds: (boundaries[from], boundaries[to]))
    }

    // The trimmed line — spaces and tabs trimmed both ends, the trimming
    // set `parseMarkdownBlocks` has always used — lives in
    // `chars[start..<end]`.
    var start = 0
    while start < count, chars[start] == " " || chars[start] == "\t" { start += 1 }
    var end = count
    while end > start, chars[end - 1] == " " || chars[end - 1] == "\t" { end -= 1 }

    let trimmed = String(chars[start..<end])
    if trimmed.isEmpty {
        return MarkdownLineScan(kind: .blank, indent: nil, marker: nil, content: nil)
    }
    let indent = range(0, start)

    // Thematic break — checked before the list markers, because `- - -`
    // and `* * *` are rules, not items. The original predicate runs on the
    // trimmed line, so the answer is the original answer.
    if isRule(trimmed) {
        return MarkdownLineScan(
            kind: .rule, indent: indent, marker: range(start, end), content: nil
        )
    }

    // ATX heading: one to six hashes, then space or end of line.
    // `#Tight` and `#######` fall through to paragraph text.
    if let (level, _) = heading(trimmed) {
        let afterHashes = start + level
        var contentStart = afterHashes
        while contentStart < end, chars[contentStart] == " " || chars[contentStart] == "\t" {
            contentStart += 1
        }
        return MarkdownLineScan(
            kind: .heading(level: level),
            indent: indent,
            marker: range(start, afterHashes),
            content: range(contentStart, end)
        )
    }

    // Unordered item: `-`, `*`, or `+`, then space or end of line. The
    // original predicate decides; the content is its trimmed rest.
    if "-*+".contains(chars[start]), afterMarker(trimmed) != nil {
        var contentStart = start + 1
        while contentStart < end, chars[contentStart] == " " || chars[contentStart] == "\t" {
            contentStart += 1
        }
        return MarkdownLineScan(
            kind: .unorderedItem(marker: chars[start]),
            indent: indent,
            marker: range(start, start + 1),
            content: range(contentStart, end)
        )
    }

    // Ordered item: digits, then `.` or `)`, then space or end. Numbers
    // too large for `Int` failed the predicate and land as paragraph text.
    if let (number, _) = orderedItem(trimmed) {
        var cursor = start
        while cursor < end, chars[cursor].isNumber { cursor += 1 }
        let closerEnd = cursor + 1
        var contentStart = closerEnd
        while contentStart < end, chars[contentStart] == " " || chars[contentStart] == "\t" {
            contentStart += 1
        }
        return MarkdownLineScan(
            kind: .orderedItem(number: number),
            indent: indent,
            marker: range(start, closerEnd),
            content: range(contentStart, end)
        )
    }

    // Blockquote line.
    if chars[start] == ">" {
        var contentStart = start + 1
        while contentStart < end, chars[contentStart] == " " || chars[contentStart] == "\t" {
            contentStart += 1
        }
        return MarkdownLineScan(
            kind: .quote,
            indent: indent,
            marker: range(start, start + 1),
            content: range(contentStart, end)
        )
    }

    // Anything else is paragraph text.
    return MarkdownLineScan(
        kind: .paragraph, indent: indent, marker: nil, content: range(start, end)
    )
}

/// The substring of `line` spanning a UTF-16 code-unit range from a
/// `MarkdownLineScan`. Scan ranges always land on character boundaries,
/// so the walk below never splits a character; an out-of-subset range
/// answers the empty string rather than trapping.
public func markdownLineSlice(_ line: String, _ range: Range<Int>) -> String {
    var start: String.Index?
    var end = line.endIndex
    var cumulative = 0
    var index = line.startIndex
    while index < line.endIndex {
        if cumulative == range.lowerBound { start = index }
        if cumulative == range.upperBound {
            end = index
            break
        }
        cumulative += line[index].utf16.count
        index = line.index(after: index)
    }
    if start == nil { start = line.endIndex }
    return String(line[start!..<end])
}

/// A line of three or more matching `-`, `*`, or `_`, spaces allowed
/// between them.
private func isRule(_ line: String) -> Bool {
    let compact = line.filter { !$0.isWhitespace }
    guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else {
        return false
    }
    return compact.allSatisfy { $0 == first }
}

/// The heading's level and inline content, or nil when the line is not a
/// heading (`#Tight`, `#######` — the seventh hash fails the space check).
private func heading(_ line: String) -> (level: Int, inline: String)? {
    var level = 0
    var index = line.startIndex
    while index < line.endIndex, line[index] == "#", level < 6 {
        level += 1
        index = line.index(after: index)
    }
    // The hashes must be followed by a space or the end of the line.
    guard level >= 1, index == line.endIndex || line[index] == " " || line[index] == "\t" else {
        return nil
    }
    let inline = String(line[index...]).trimmingCharacters(in: .whitespaces)
    return (level, inline)
}

/// The text after an unordered marker, or nil when the line does not open
/// an item (the marker must be followed by space or end of line).
private func afterMarker(_ line: String) -> String? {
    let rest = line.dropFirst()
    if rest.isEmpty { return "" }
    guard let first = rest.first, first == " " || first == "\t" else { return nil }
    return String(rest).trimmingCharacters(in: .whitespaces)
}

/// An ordered item's number and inline content, or nil when the line does
/// not open one — including numbers too large for `Int`, which degrade to
/// paragraph text rather than panic.
private func orderedItem(_ line: String) -> (number: Int, inline: String)? {
    var digits = ""
    var index = line.startIndex
    while index < line.endIndex, line[index].isNumber {
        digits.append(line[index])
        index = line.index(after: index)
    }
    guard !digits.isEmpty, index < line.endIndex, line[index] == "." || line[index] == ")" else {
        return nil
    }
    guard let number = Int(digits) else { return nil }
    let rest = line[line.index(after: index)...]
    if rest.isEmpty { return (number, "") }
    guard let first = rest.first, first == " " || first == "\t" else { return nil }
    return (number, String(rest).trimmingCharacters(in: .whitespaces))
}