import SwiftUI
import TomKit

/// Snippet words as one `Text`: the wire's `<mark>…</mark>` markers gone from
/// the words themselves and the hit runs bolded — exactly what the old app's
/// `_snippet` span-builder put on screen. Its tinted plate behind each hit
/// waits for the Liquid Glass pass; the bold marks the words as hits now.
/// Plain runs carry no explicit style, so they inherit whatever the caller
/// asks of this view — a callout subtitle stays a callout subtitle through a
/// hit word, as the old app's `TextSpan`s inherited their surrounding style.
///
/// The line is *one* concatenated `Text` rather than a stack of texts: a
/// snippet is one sentence, and its tests read sentences as single content
/// strings — "Talked about the revenue deck" must answer as a whole, where
/// separate runs would answer as fragments of runs instead.
struct SnippetText: View {
    let raw: String

    var body: some View {
        // Joined by Text interpolation — the SDK's own deprecation note for
        // `Text + Text` points here, and interpolating one Text into another
        // keeps each run's styling, which is what makes the bold survive.
        var result = Text(verbatim: "")
        for segment in Snippet.segments(raw) {
            let piece = Text(verbatim: segment.text)
            // The `Text(...)` wrapper is load-bearing: the same literal on
            // its own type-checks to String, which then cannot be assigned
            // back into `result`.
            result = segment.hit
                ? Text("\(result)\(piece.bold())")
                : Text("\(result)\(piece)")
        }
        return result
    }
}
