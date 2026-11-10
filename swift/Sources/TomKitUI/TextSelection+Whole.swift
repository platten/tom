import SwiftUI

extension TextSelection {
    /// The ledger's Ruling D convention: a pre-filled field whose focus a
    /// screen *grants* (autofocus on open, or the debug walk's focus write)
    /// also selects its whole text, because on macOS typing replaces the
    /// selection — which is what makes "type the new value" mean *replace*
    /// rather than append, exactly as live's form fields behaved when a
    /// test tapped into them. Nil when there is nothing to select.
    static func whole(_ text: String) -> TextSelection? {
        guard !text.isEmpty else { return nil }
        return TextSelection(range: text.startIndex..<text.endIndex)
    }
}
