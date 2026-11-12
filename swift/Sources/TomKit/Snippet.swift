import Foundation

/// One run of snippet words: either plain context or a search hit. The split
/// of a core FTS snippet into these runs is `Snippet.segments`; the search
/// screen renders plain runs as ordinary text and hit runs bolded, with the
/// `<mark>` markers gone from the words themselves — exactly what the old app's
/// `_snippet` span-builder did visually.
public struct SnippetSegment: Equatable {
    public var text: String
    public var hit: Bool

    public init(text: String, hit: Bool) {
        self.text = text
        self.hit = hit
    }
}

/// The wire's snippet grammar: the core wraps each matched word group in
/// `<mark>…</mark>` (see the `snippet` fields in Domain.swift). This is pure
/// splitting — no HTML engine, no escaping story — because the markers are
/// TOM's own core's punctuation over its own FTS text, nothing a user typed.
public enum Snippet {
    /// Splits `raw` on `<mark>…</mark>` pairs, in order: plain runs between
    /// pairs (omitted when empty), hit runs inside them (kept even when empty
    /// — a pair around nothing is still a pair). An open tag with no close is
    /// content, not a boundary: the rest of the string, marker characters and
    /// all, lands as one plain run, which is the simplest honest reading of a
    /// wire that should not have sent it. A string with no open tag at all —
    /// including the empty string, which one empty plain run describes — is
    /// one plain segment.
    public static func segments(_ raw: String) -> [SnippetSegment] {
        var segments: [SnippetSegment] = []
        var rest = raw[...]
        while let open = rest.range(of: "<mark>") {
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "</mark>") else {
                segments.append(SnippetSegment(text: String(rest), hit: false))
                return segments
            }
            let before = rest[..<open.lowerBound]
            if !before.isEmpty {
                segments.append(SnippetSegment(text: String(before), hit: false))
            }
            segments.append(
                SnippetSegment(text: String(afterOpen[..<close.lowerBound]), hit: true)
            )
            rest = afterOpen[close.upperBound...]
        }
        if !rest.isEmpty || segments.isEmpty {
            segments.append(SnippetSegment(text: String(rest), hit: false))
        }
        return segments
    }
}
