import Foundation
import TomKit

// The live editor's presentation plan: what the editor paints, conceals,
// and decorates on each logical line of a note field — decided over the
// *original* source string, never over a second buffer. The plan is pure
// and view-free (ranges are UTF-16 code-unit offsets into the source the
// editor was handed), so the editor is left with one job: apply the plan
// and keep the caret honest.
//
// The inline half rides Foundation's markdown parser — the same family of
// call the read view's `inlineRuns` makes — in the one configuration that
// gives the editor what it needs:
//
//     AttributedString.MarkdownParsingOptions(
//         interpretedSyntax: .inlineOnlyPreservingWhitespace,
//         appliesSourcePositionAttributes: true)
//
// That parse reports, for every run, where its characters came from in the
// source: 1-based UTF-8 byte columns, inclusive on both ends (measured —
// an emoji's four UTF-8 bytes span four columns, so the UTF-8→UTF-16
// conversion below is load-bearing, not a formality). The gaps *between*
// run coverage are exactly the delimiters the parser consumed — the
// candidate concealments. But a gap is only concealed when the grammar
// below verifies it as a delimiter the subset actually uses; anything
// else — an image's `![`, a titled link's `](url "title")`, an escape the
// parser left literal — makes the whole line degrade to editable source
// rather than render a half-verified approximation. The read view stays
// the renderer of record; the editor only mirrors what it can prove.

/// How a concealed range hides. Inline delimiters shrink to near-zero
/// font — Edmund's technique, which keeps the source's character count
/// while collapsing the syntax's visual footprint. Decorated block markers
/// (an unordered item's `-`, a rule's dashes) instead keep their natural
/// width under a clear foreground: the bullet and the rule draw over that
/// footprint, and a shrunk marker would let the bullet land on the
/// content's first character.
public enum MarkdownConcealmentStyle: Equatable, Sendable {
    case shrink
    case keepWidth
}

/// What draws over a rendered line.
public enum MarkdownLineDecoration: Equatable, Sendable {
    /// A bullet glyph drawn over the line's marker range.
    case bullet
    /// A thin rule drawn across the line's width.
    case rule
}

/// One styled run of a line's inline content. The range is an absolute
/// UTF-16 offset into the source; the flags say which attributes the
/// editor paints over it. A run carries several flags when the markup
/// nests (`**bold *and italic***` style).
public struct MarkdownLiveStyle: Equatable, Sendable {
    public var range: NSRange
    public var bold: Bool
    public var italic: Bool
    public var code: Bool
    public var strike: Bool
    public var link: Bool

    public init(
        range: NSRange, bold: Bool = false, italic: Bool = false,
        code: Bool = false, strike: Bool = false, link: Bool = false
    ) {
        self.range = range
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }
}

/// One logical line's complete presentation plan. The line's range spans
/// the line *including* its trailing newline — the last line of the source
/// has none. A soft wrap is not a new logical line: wrapping happens
/// inside the editor's layout, and the plan never speaks of it.
public struct MarkdownLiveLine: Equatable, Sendable {
    /// The line's span in the source, trailing newline included.
    public var range: NSRange
    /// The block classification — the same kind the block parser reports.
    public var kind: MarkdownLineScan.Kind
    /// Inline style runs over the content; empty when the line carries no
    /// verified markup, or when its inline content failed verification.
    public var styles: [MarkdownLiveStyle]
    /// Ranges to conceal. Never a newline, a prose character, or
    /// non-syntax whitespace — the grammar below guarantees it.
    public var concealments: [NSRange]
    public var concealmentStyle: MarkdownConcealmentStyle
    /// Ranges painted secondary: quote content, ordered-list numerals.
    public var secondaryRanges: [NSRange]
    /// The heading's level, when the line is a heading — the editor picks
    /// the font from it, mirroring the read view's hierarchy.
    public var headingLevel: Int?
    /// The content's absolute range — where the heading font (and only
    /// the heading font) lands. Nil for blank and rule lines.
    public var contentRange: NSRange?
    /// The bullet or rule drawn over the line, when it carries one.
    public var decoration: MarkdownLineDecoration?
    /// The range the decoration draws over: the marker for a bullet, the
    /// whole syntax for a rule. Nil when the line carries no decoration.
    public var decorationAnchor: NSRange?
    /// The prefix whose layout width the editor measures and indents
    /// wrapped lines under (list items hang their content). Nil when the
    /// line needs no hanging indent.
    public var hangingPrefix: NSRange?
    /// A uniform inset for the whole line — blockquotes sit 14pt in, like
    /// the read view's padding.
    public var inset: CGFloat?

    public init(
        range: NSRange, kind: MarkdownLineScan.Kind, styles: [MarkdownLiveStyle] = [],
        concealments: [NSRange] = [], concealmentStyle: MarkdownConcealmentStyle = .shrink,
        secondaryRanges: [NSRange] = [], headingLevel: Int? = nil,
        contentRange: NSRange? = nil,
        decoration: MarkdownLineDecoration? = nil, decorationAnchor: NSRange? = nil,
        hangingPrefix: NSRange? = nil, inset: CGFloat? = nil
    ) {
        self.range = range
        self.kind = kind
        self.styles = styles
        self.concealments = concealments
        self.concealmentStyle = concealmentStyle
        self.secondaryRanges = secondaryRanges
        self.headingLevel = headingLevel
        self.contentRange = contentRange
        self.decoration = decoration
        self.decorationAnchor = decorationAnchor
        self.hangingPrefix = hangingPrefix
        self.inset = inset
    }
}

/// The inline half of a line's plan: what the parser proved, and whether
/// the proof held. `verified == false` degrades the line to editable
/// source — the editor keeps the block chrome (a bullet, a heading font)
/// but drops every inline style and concealment.
struct InlinePlanResult {
    var styles: [MarkdownLiveStyle]
    var concealments: [NSRange]
    var verified: Bool
}

/// The presentation plan for a whole source string: one entry per logical
/// line, in order. Pure over its input — the same source always answers
/// the same plan, so the editor caches it per distinct source and
/// caret-only changes never reparse.
public enum MarkdownLivePresentation {
    /// A blockquote's content sits 14pt in — the read view's padding,
    /// mirrored so the two views agree.
    static let quoteInset: CGFloat = 14

    public static func plan(for source: String) -> [MarkdownLiveLine] {
        var lines: [MarkdownLiveLine] = []
        var offset = 0
        let components = source.components(separatedBy: "\n")
        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            lines.append(plan(forLine: component, base: offset, hasNewline: !isLast))
            offset += component.utf16.count + (isLast ? 0 : 1)
        }
        return lines
    }

    /// Plans one logical line. `component` carries no newline (the source
    /// was split on it); `base` is the line's UTF-16 offset in the source;
    /// `hasNewline` says whether the trailing newline belongs to the line.
    static func plan(forLine component: String, base: Int, hasNewline: Bool) -> MarkdownLiveLine {
        let scan = scanMarkdownLine(component)
        let lineRange = NSRange(location: base, length: component.utf16.count + (hasNewline ? 1 : 0))

        // Line-relative → source-absolute.
        func absolute(_ range: Range<Int>) -> NSRange {
            NSRange(location: base + range.lowerBound, length: range.count)
        }

        // The line's inline content, and the proof of its markup.
        let content = contentText(component, scan)
        let inline = inlinePlan(content: content, contentBase: base + (scan.content?.lowerBound ?? 0))
        let inlineStyles = inline.verified ? inline.styles : []
        let inlineConcealments = inline.verified ? inline.concealments : []

        switch scan.kind {
        case .blank:
            return MarkdownLiveLine(range: lineRange, kind: .blank)

        case .rule:
            guard let marker = scan.marker else {
                return MarkdownLiveLine(range: lineRange, kind: .rule)
            }
            return MarkdownLiveLine(
                range: lineRange, kind: .rule,
                concealments: [absolute(marker)], concealmentStyle: .keepWidth,
                decoration: .rule, decorationAnchor: absolute(marker)
            )

        case .heading(let level):
            var concealments = inlineConcealments
            if let marker = scan.marker { concealments.append(absolute(marker)) }
            return MarkdownLiveLine(
                range: lineRange, kind: .heading(level: level),
                styles: inlineStyles, concealments: concealments,
                concealmentStyle: .shrink, headingLevel: level,
                contentRange: scan.content.map(absolute)
            )

        case .unorderedItem(let marker):
            var concealments = inlineConcealments
            var anchor: NSRange?
            if let range = scan.marker {
                concealments.append(absolute(range))
                anchor = absolute(range)
            }
            return MarkdownLiveLine(
                range: lineRange, kind: .unorderedItem(marker: marker),
                styles: inlineStyles, concealments: concealments,
                concealmentStyle: .keepWidth,
                contentRange: scan.content.map(absolute),
                decoration: .bullet, decorationAnchor: anchor,
                hangingPrefix: hangingPrefix(scan, base: base)
            )

        case .orderedItem(let number):
            // The numeral stays visible — the reader counts — in secondary
            // ink, and wrapped content hangs under the content, not the
            // number.
            return MarkdownLiveLine(
                range: lineRange, kind: .orderedItem(number: number),
                styles: inlineStyles, concealments: inlineConcealments,
                secondaryRanges: scan.marker.map { [absolute($0)] } ?? [],
                contentRange: scan.content.map(absolute),
                hangingPrefix: hangingPrefix(scan, base: base)
            )

        case .quote:
            var concealments = inlineConcealments
            if let marker = scan.marker { concealments.append(absolute(marker)) }
            return MarkdownLiveLine(
                range: lineRange, kind: .quote,
                styles: inlineStyles, concealments: concealments,
                concealmentStyle: .shrink,
                secondaryRanges: scan.content.map { [absolute($0)] } ?? [],
                contentRange: scan.content.map(absolute),
                inset: quoteInset
            )

        case .paragraph:
            return MarkdownLiveLine(
                range: lineRange, kind: .paragraph,
                styles: inlineStyles, concealments: inlineConcealments,
                concealmentStyle: .shrink,
                contentRange: scan.content.map(absolute)
            )
        }
    }

    /// The scan's inline content as text — the trimmed slice the line's
    /// markup lives in.
    static func contentText(_ component: String, _ scan: MarkdownLineScan) -> String {
        guard let content = scan.content else { return "" }
        return markdownLineSlice(component, content)
    }

    /// The hanging prefix: everything before the content on the first line
    /// (indent, marker, and the space between) — its layout width is where
    /// wrapped lines align.
    static func hangingPrefix(_ scan: MarkdownLineScan, base: Int) -> NSRange? {
        guard let content = scan.content else { return nil }
        return NSRange(location: base, length: content.lowerBound)
    }

    // MARK: - The inline half

    /// Parses one line's content and turns the parser's source positions
    /// into verified style runs and concealments — all absolute UTF-16.
    ///
    /// Every run must prove itself: its claimed source span must exist,
    /// land on character boundaries, and cut out exactly the run's text.
    /// The gaps between run coverage are the consumed delimiters; each is
    /// concealed only when `verifiedDelimiter` recognises it as syntax the
    /// subset uses. One failure anywhere degrades the whole line — the
    /// editor would rather show honest source than a half-verified render.
    static func inlinePlan(content: String, contentBase: Int) -> InlinePlanResult {
        guard !content.isEmpty else {
            return InlinePlanResult(styles: [], concealments: [], verified: true)
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            appliesSourcePositionAttributes: true
        )
        let parsed: AttributedString
        do {
            parsed = try AttributedString(markdown: content, options: options)
        } catch {
            return InlinePlanResult(styles: [], concealments: [], verified: false)
        }

        // UTF-8 byte offset → UTF-16 code-unit offset, at every character
        // boundary plus the end sentinel. The parser's columns are UTF-8
        // bytes; AppKit speaks UTF-16; an emoji makes the two disagree.
        var boundary: [Int: Int] = [:]
        var utf8 = 0
        var utf16 = 0
        for character in content {
            boundary[utf8] = utf16
            utf8 += String(character).utf8.count
            utf16 += String(character).utf16.count
        }
        boundary[utf8] = utf16

        let unverified = InlinePlanResult(styles: [], concealments: [], verified: false)

        // Every run's verified span, in source order.
        var coverage: [(start: Int, end: Int, style: MarkdownLiveStyle?)] = []
        var lastEnd = 0
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            guard !text.isEmpty else { continue }
            guard
                let position = run[keyPath: \.markdownSourcePosition],
                position.startLine == 1, position.endLine == 1,
                let start = boundary[position.startColumn - 1],
                let end = boundary[position.endColumn],
                end >= start
            else { return unverified }
            // Runs may not overlap or run backwards through the source.
            guard start >= lastEnd else { return unverified }
            lastEnd = end
            // The run's text must be exactly the source span it claims.
            guard markdownLineSlice(content, start..<end) == text else { return unverified }

            let intent = run.inlinePresentationIntent
            let style = MarkdownLiveStyle(
                range: NSRange(location: contentBase + start, length: end - start),
                bold: intent?.contains(.stronglyEmphasized) == true,
                italic: intent?.contains(.emphasized) == true,
                code: intent?.contains(.code) == true,
                strike: intent?.contains(.strikethrough) == true,
                link: run.link != nil
            )
            let carriesMarkup =
                style.bold || style.italic || style.code || style.strike || style.link
            coverage.append((start, end, carriesMarkup ? style : nil))
        }

        // The gaps between coverage are the consumed delimiters — verify
        // each against the subset's grammar. Whitespace the parser left
        // uncovered stays source (it is never syntax); anything else
        // unrecognised degrades the line.
        var concealments: [NSRange] = []
        var cursor = 0
        func gapPlan(from: Int, to: Int) -> Bool {
            guard from < to else { return true }
            let gap = markdownLineSlice(content, from..<to)
            if gap.allSatisfy({ $0 == " " || $0 == "\t" }) { return true }
            guard verifiedDelimiter(gap) else { return false }
            concealments.append(NSRange(location: contentBase + from, length: to - from))
            return true
        }
        for entry in coverage {
            guard gapPlan(from: cursor, to: entry.start) else { return unverified }
            cursor = entry.end
        }
        guard gapPlan(from: cursor, to: content.utf16.count) else { return unverified }

        return InlinePlanResult(
            styles: coverage.compactMap { $0.style },
            concealments: concealments,
            verified: true
        )
    }

    /// Whether a gap's text is delimiter syntax the subset actually uses:
    /// a run of emphasis/code/strikethrough characters, a lone link
    /// opener `[`, or a link closer `](url)` with no whitespace inside.
    /// Everything else — an image's `![`, a titled link's `](url "title")`
    /// — fails, and the line degrades to source.
    static func verifiedDelimiter(_ gap: String) -> Bool {
        if gap.allSatisfy({ "*_~`".contains($0) }) { return true }
        if gap == "[" { return true }
        if gap.hasPrefix("]("), gap.hasSuffix(")") {
            let inner = gap.dropFirst(2).dropLast()
            return !inner.contains(" ") && !inner.contains("\t")
        }
        return false
    }
}