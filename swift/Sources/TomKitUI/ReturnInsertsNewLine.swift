import SwiftUI

/// The Return in the four note fields must land as a newline, not as a
/// commit: left to the field editor it committed the field and re-armed it
/// with the whole text selected, so the next keystroke replaced everything
/// and a second line was never reachable (RecordView's header tells the
/// rest). The intercept writes the newline itself at the caret — a reported
/// selection is replaced by it, and a field with no selection to report
/// takes it at the end.
///
/// The field editor holds the edit state between commits, so the text
/// binding can lag the selection by a keystroke (witnessed: text "on" while
/// the selection stood at 3..<3). The write waits — bounded — for the two
/// to agree, so the newline lands where the caret actually is; the caret is
/// then parked after the inserted newline, so typing continues on the new
/// line. Both note-bearing screens use it — the record sheet and the editor.
extension View {
    func returnInsertsNewLine(
        text: Binding<String>,
        selection: Binding<TextSelection?>
    ) -> some View {
        onKeyPress(.return) {
            Task { @MainActor in
                var current = text.wrappedValue
                for _ in 0..<50 {
                    let caughtUp = selection.wrappedValue.map { sel -> Bool in
                        if case .selection(let range) = sel.indices {
                            return range.upperBound <= current.endIndex
                        }
                        return true
                    } ?? true
                    if caughtUp { break }
                    try? await Task.sleep(for: .milliseconds(10))
                    current = text.wrappedValue
                }
                var lower = current.endIndex
                var upper = current.endIndex
                if case .selection(let range) = selection.wrappedValue?.indices {
                    lower = min(range.lowerBound, current.endIndex)
                    upper = min(range.upperBound, current.endIndex)
                    if upper < lower { upper = lower }
                }
                let lowerOffset = current.distance(from: current.startIndex, to: lower)
                var updated = current
                updated.replaceSubrange(lower..<upper, with: "\n")
                text.wrappedValue = updated
                let caret = updated.index(updated.startIndex, offsetBy: lowerOffset + 1)
                selection.wrappedValue = TextSelection(range: caret..<caret)
            }
            return .handled
        }
    }
}