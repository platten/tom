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
        let line = rawLine.trimmingCharacters(in: .whitespaces)

        // Blank: the separator.
        if line.isEmpty {
            flushParagraph()
            continue
        }

        // Thematic break — checked before the list markers, because
        // `- - -` and `* * *` are rules, not items.
        if isRule(line) {
            flushParagraph()
            blocks.append(.rule)
            continue
        }

        // ATX heading: one to six hashes, then space or end of line.
        // `#Tight` and `#######` fall through to paragraph text.
        if let (level, inline) = heading(line) {
            flushParagraph()
            blocks.append(.heading(level: level, inline: inline))
            continue
        }

        // Unordered item: `-`, `*`, or `+`, then space or end of line.
        if let marker = line.first, "-*+".contains(marker),
           let inline = afterMarker(line) {
            flushParagraph()
            blocks.append(.unorderedItem(inline: inline))
            continue
        }

        // Ordered item: digits, then `.` or `)`, then space or end.
        if let (number, inline) = orderedItem(line) {
            flushParagraph()
            blocks.append(.orderedItem(number: number, inline: inline))
            continue
        }

        // Blockquote line.
        if line.hasPrefix(">") {
            flushParagraph()
            blocks.append(.quote(inline: String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            continue
        }

        // Anything else is paragraph text; consecutive lines merge.
        paragraph.append(line)
    }
    flushParagraph()
    return blocks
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