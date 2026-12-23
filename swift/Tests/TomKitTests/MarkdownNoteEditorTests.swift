import XCTest
import AppKit
@testable import TomKitUI

// The editor's contract, exercised on the real AppKit view — no window, no
// input method, no SwiftUI. Everything the plan pins about the native
// editor lives here: the raw string in and out, concealment and reveal in
// the storage attributes, undo scoped per field, external replacement
// without echo, and the deferral that keeps glyphs still under the pointer
// and marked text.
@MainActor
final class MarkdownNoteEditorTests: XCTestCase {

    // MARK: - Helpers

    private func makeCoordinator(
        onTextChange: @escaping (String) -> Void = { _ in },
        onFocusChange: @escaping (Bool) -> Void = { _ in }
    ) -> MarkdownNoteEditorCoordinator {
        let coordinator = MarkdownNoteEditorCoordinator()
        coordinator.onTextChange = onTextChange
        coordinator.onFocusChange = onFocusChange
        return coordinator
    }

    private func attributes(
        _ coordinator: MarkdownNoteEditorCoordinator, at location: Int
    ) -> [NSAttributedString.Key: Any] {
        coordinator.textView.textStorage?.attributes(at: location, effectiveRange: nil) ?? [:]
    }

    private func font(_ attributes: [NSAttributedString.Key: Any]) -> NSFont? {
        attributes[.font] as? NSFont
    }

    private func color(_ attributes: [NSAttributedString.Key: Any]) -> NSColor? {
        attributes[.foregroundColor] as? NSColor
    }

    private func isBold(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
        font(attributes)?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
    }

    private func isClear(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
        color(attributes) == NSColor.clear
    }

    /// The headless editing dance: the sanctioned programmatic edit path,
    /// which fires the delegate exactly like typing does.
    private func type(
        _ coordinator: MarkdownNoteEditorCoordinator, in range: NSRange, replacement: String
    ) {
        let textView = coordinator.textView
        textView.shouldChangeText(in: range, replacementString: replacement)
        textView.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
    }

    // MARK: - Typing publishes the raw string

    func testEditingDancePublishesRawStringAndConcealsDelimiters() {
        var published: [String] = []
        let coordinator = makeCoordinator(onTextChange: { published.append($0) })
        type(coordinator, in: NSRange(location: 0, length: 0), replacement: "hello **world**")

        // The binding hears the raw source — delimiters included.
        XCTAssertEqual(published, ["hello **world**"])
        XCTAssertEqual(coordinator.textView.string, "hello **world**")

        // The storage shows the styling: "world" bold, both delimiter pairs
        // concealed (clear foreground) at their exact ranges.
        XCTAssertTrue(isBold(attributes(coordinator, at: 8)), "world should be bold")
        XCTAssertTrue(isClear(attributes(coordinator, at: 6)), "opening ** should be concealed")
        XCTAssertTrue(isClear(attributes(coordinator, at: 13)), "closing ** should be concealed")
        XCTAssertFalse(isClear(attributes(coordinator, at: 0)), "prose stays visible")
    }

    func testTypingAttributesResetToBodyDefault() {
        let coordinator = makeCoordinator()
        type(coordinator, in: NSRange(location: 0, length: 0), replacement: "hello **world**")
        let typing = coordinator.textView.typingAttributes
        XCTAssertEqual(font(typing)?.pointSize, MarkdownNoteEditorCoordinator.bodyFont.pointSize)
        XCTAssertEqual(color(typing), NSColor.labelColor)
    }

    func testReturnReplacesTheSelectionNatively() {
        // The old ReturnInsertsNewLine workaround existed because SwiftUI's
        // TextField ate Return. The native view replaces the selection with
        // the newline through the standard editing system — no workaround.
        let coordinator = makeCoordinator()
        type(coordinator, in: NSRange(location: 0, length: 0), replacement: "hello world")
        type(
            coordinator, in: NSRange(location: 6, length: 5), replacement: "\n"
        )
        XCTAssertEqual(coordinator.textView.string, "hello \n")
    }

    // MARK: - Undo

    func testUndoAndRedoWalkTheRawString() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("")
        let textView = coordinator.textView
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.insertText("b", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(textView.string, "ab")

        // Undo is scoped to this field: the overridden manager carries the
        // registrations and nothing else's history. Consecutive programmatic
        // edits group into one undo step — the harness drives the text system
        // directly; real typing walks keystroke-by-keystroke (verified on
        // target, not here).
        XCTAssertTrue(textView.undoManager?.canUndo ?? false, "typing should register undo")
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "")
        textView.undoManager?.redo()
        XCTAssertEqual(textView.string, "ab")
    }

    // MARK: - External replacement

    func testExternalReplacementReplacesClampsAndClearsUndoWithoutEcho() {
        var published: [String] = []
        let coordinator = makeCoordinator(onTextChange: { published.append($0) })
        coordinator.applyExternal("first **note**")
        published.removeAll()

        coordinator.textView.setSelectedRange(NSRange(location: 99, length: 3))
        coordinator.applyExternal("second")

        XCTAssertEqual(coordinator.textView.string, "second")
        XCTAssertLessThanOrEqual(coordinator.textView.selectedRange().location, 6)
        XCTAssertFalse(coordinator.textView.undoManager?.canUndo ?? true, "stale undo clears")
        // The replacement came from outside; the binding is not echoed.
        XCTAssertEqual(published, [])
        // And the new text is presented like any other.
        XCTAssertTrue(isBold(attributes(coordinator, at: 0)) == false)
    }

    func testExternalReplacementSnapsSelectionToCharacterBoundary() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("placeholder text")
        // A selection landing inside the surrogate pair of an emoji walks
        // back to the pair's start — a valid character boundary.
        coordinator.textView.setSelectedRange(NSRange(location: 1, length: 0))
        coordinator.applyExternal("🎉 done")
        XCTAssertEqual(coordinator.textView.selectedRange().location, 0)
    }

    // MARK: - Reveal follows the caret

    func testCaretLineShowsSourceWhileOtherLinesRender() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("**a**\n*b c*\n**d**")
        var focused = false
        coordinator.onFocusChange = { focused = $0 }

        coordinator.focusDidChange(focused: true)
        XCTAssertTrue(focused)
        coordinator.textView.setSelectedRange(NSRange(location: 7, length: 1)) // 'b', line 2
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))

        // The caret's line shows literal source; the others render.
        XCTAssertFalse(isClear(attributes(coordinator, at: 6)), "caret line shows source")
        XCTAssertTrue(isClear(attributes(coordinator, at: 0)), "other lines render")
        XCTAssertTrue(isClear(attributes(coordinator, at: 12)), "other lines render")
    }

    func testFocusLossRendersEveryLine() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("**a**\nb")
        coordinator.focusDidChange(focused: true)
        coordinator.textView.setSelectedRange(NSRange(location: 2, length: 1))
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertFalse(isClear(attributes(coordinator, at: 0)))

        coordinator.focusDidChange(focused: false)
        XCTAssertTrue(isClear(attributes(coordinator, at: 0)), "no focus, everything renders")
    }

    func testSelectionEndingAtNextLineStartLeavesThatLineRendered() {
        let coordinator = makeCoordinator()
        // Lines: "ab\n" (0..<3), "**cd**" (3..<9).
        coordinator.applyExternal("ab\n**cd**")
        coordinator.focusDidChange(focused: true)

        // A selection ending exactly at the next line's start does not
        // reveal it.
        coordinator.textView.setSelectedRange(NSRange(location: 1, length: 2))
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(isClear(attributes(coordinator, at: 3)), "next line stays rendered")

        // Stepping into the next line reveals it.
        coordinator.textView.setSelectedRange(NSRange(location: 5, length: 1))
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertFalse(isClear(attributes(coordinator, at: 3)), "caret line shows source")
    }

    func testEndOfBufferSelectionRevealsTheInsertionLine() {
        // The pure rule, pinned without a view: a zero-length selection at
        // the buffer's end reveals the last logical line.
        let lines = [
            MarkdownLiveLine(range: NSRange(location: 0, length: 3), kind: .paragraph),
            MarkdownLiveLine(range: NSRange(location: 3, length: 0), kind: .blank),
        ]
        let revealed = MarkdownNoteEditorCoordinator.revealedLineIndices(
            lines: lines, sourceLength: 3,
            selectedRange: NSRange(location: 3, length: 0), hasFocus: true
        )
        XCTAssertEqual(revealed, Set([1]))

        let unfocused = MarkdownNoteEditorCoordinator.revealedLineIndices(
            lines: lines, sourceLength: 3,
            selectedRange: NSRange(location: 3, length: 0), hasFocus: false
        )
        XCTAssertEqual(unfocused, [])
    }

    // MARK: - Deferral

    func testMarkedTextDefersRestylingUntilItEnds() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("**a**\n**b**")
        coordinator.focusDidChange(focused: true)
        coordinator.textView.setSelectedRange(NSRange(location: 2, length: 1)) // 'a', line 1
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertFalse(isClear(attributes(coordinator, at: 0)), "caret line shows source")
        XCTAssertTrue(isClear(attributes(coordinator, at: 6)), "other line renders")

        // A composition is marked: the restyle waits.
        coordinator.markedRangeOverride = NSRange(location: 2, length: 1)
        XCTAssertTrue(coordinator.shouldDeferRestyling())
        coordinator.textView.setSelectedRange(NSRange(location: 8, length: 1)) // 'b', line 2
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(isClear(attributes(coordinator, at: 6)), "deferred: still rendered")

        // The composition ends: the deferred restyle lands.
        coordinator.markedRangeOverride = nil
        coordinator.dragEnded()
        XCTAssertFalse(isClear(attributes(coordinator, at: 6)), "caret line now shows source")
        XCTAssertTrue(isClear(attributes(coordinator, at: 0)), "old line renders again")
    }

    func testDragSelectionDefersRestylingUntilRelease() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("**a**\n**b**")
        coordinator.focusDidChange(focused: true)
        coordinator.textView.setSelectedRange(NSRange(location: 2, length: 1))
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))

        // The drag is in flight: glyphs must not move under the pointer.
        coordinator.textView.isDragging = true
        coordinator.textView.setSelectedRange(NSRange(location: 8, length: 1))
        coordinator.textViewDidChangeSelection(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(isClear(attributes(coordinator, at: 6)), "deferred during drag")

        coordinator.textView.isDragging = false
        coordinator.dragEnded()
        XCTAssertFalse(isClear(attributes(coordinator, at: 6)), "restyled on release")
    }

    // MARK: - Presentation is presentation-only

    func testPresentationRegistersNoUndoAndPublishesNothing() {
        var published: [String] = []
        let coordinator = makeCoordinator(onTextChange: { published.append($0) })
        coordinator.applyExternal("hello **world**")
        published.removeAll()

        coordinator.restyle()
        coordinator.restyle()

        XCTAssertEqual(published, [], "presentation-only updates publish nothing")
        XCTAssertFalse(coordinator.textView.undoManager?.canUndo ?? true, "no undo registrations")
    }

    // MARK: - Raw clipboard

    func testCopyAndPasteActOnTheRawMarkdown() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("**bold**")
        let textView = coordinator.textView
        XCTAssertFalse(textView.isRichText, "plain text semantics: the source is the content")

        textView.setSelectedRange(NSRange(location: 0, length: 8))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        textView.copy(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "**bold**", "copy carries the source")

        textView.setSelectedRange(NSRange(location: 8, length: 0))
        textView.paste(nil)
        XCTAssertEqual(textView.string, "**bold****bold**", "paste inserts the raw source")
    }

    // MARK: - Measurement

    func testMeasureHeightRespectsTheSheetsLineBounds() {
        let coordinator = makeCoordinator()
        let line = coordinator.lineHeight(of: MarkdownNoteEditorCoordinator.bodyFont)

        // The floor: three short lines still fill twenty-two.
        coordinator.minLinesForMeasurement = 22
        coordinator.appliedMaxLines = nil
        let short = "one\ntwo\nthree"
        let shortPlan = MarkdownLivePresentation.plan(for: short)
        XCTAssertEqual(
            coordinator.measureHeight(lines: shortPlan, source: short, width: 300),
            22 * line, accuracy: 0.5
        )

        // The ceiling: thirty lines cap at ten, scrolling the rest.
        coordinator.minLinesForMeasurement = 4
        coordinator.appliedMaxLines = 10
        let long = (1...30).map { "line \($0)" }.joined(separator: "\n")
        let longPlan = MarkdownLivePresentation.plan(for: long)
        XCTAssertEqual(
            coordinator.measureHeight(lines: longPlan, source: long, width: 300),
            10 * line, accuracy: 0.5
        )

        // No ceiling: the field grows with the text.
        coordinator.appliedMaxLines = nil
        let grown = coordinator.measureHeight(lines: longPlan, source: long, width: 300)
        XCTAssertEqual(grown, 30 * line, accuracy: 2)
    }

    // MARK: - Sheet integration surface

    func testUpdateCarriesLabelAndIdentifierToTheNativeView() {
        let coordinator = makeCoordinator()
        coordinator.update(
            text: "roses text", label: "Roses (wins, things going well)", identifier: "roses",
            isFocused: false, selectAllToken: nil, minLines: 4, maxLines: nil, width: 300,
            onTextChange: { _ in }, onFocusChange: { _ in }, onTab: nil
        )
        XCTAssertEqual(coordinator.textView.accessibilityLabel(), "Roses (wins, things going well)")
        XCTAssertEqual(coordinator.textView.accessibilityIdentifier(), "roses")
        XCTAssertEqual(coordinator.textView.string, "roses text")
    }

    func testSelectAllTokenIsOneShot() {
        let coordinator = makeCoordinator()
        coordinator.applyExternal("hello")
        let token = UUID()

        coordinator.update(
            text: "hello", label: "n", identifier: "n", isFocused: false,
            selectAllToken: token, minLines: 4, maxLines: nil, width: 300,
            onTextChange: { _ in }, onFocusChange: { _ in }, onTab: nil
        )
        XCTAssertEqual(coordinator.textView.selectedRange(), NSRange(location: 0, length: 5))

        // The same token does not re-select.
        coordinator.textView.setSelectedRange(NSRange(location: 2, length: 0))
        coordinator.update(
            text: "hello", label: "n", identifier: "n", isFocused: false,
            selectAllToken: token, minLines: 4, maxLines: nil, width: 300,
            onTextChange: { _ in }, onFocusChange: { _ in }, onTab: nil
        )
        XCTAssertEqual(coordinator.textView.selectedRange(), NSRange(location: 2, length: 0))

        // A new token selects again.
        coordinator.update(
            text: "hello", label: "n", identifier: "n", isFocused: false,
            selectAllToken: UUID(), minLines: 4, maxLines: nil, width: 300,
            onTextChange: { _ in }, onFocusChange: { _ in }, onTab: nil
        )
        XCTAssertEqual(coordinator.textView.selectedRange(), NSRange(location: 0, length: 5))
    }

    func testFocusRequestIsHarmlessWithoutAWindow() {
        // Headless: the request must not crash or fake a first responder.
        let coordinator = makeCoordinator()
        coordinator.applyExternal("text")
        coordinator.update(
            text: "text", label: "n", identifier: "n", isFocused: true,
            selectAllToken: nil, minLines: 4, maxLines: nil, width: 300,
            onTextChange: { _ in }, onFocusChange: { _ in }, onTab: nil
        )
        XCTAssertNil(coordinator.textView.window)
    }

    func testWidthReportRemeasuresWithoutAnUpdatePass() {
        // The scroll view reports its own width — SwiftUI's update pass is
        // not guaranteed after the first layout, and a field whose width
        // arrives late must still grow to its content.
        let coordinator = makeCoordinator()
        coordinator.applyExternal("one\ntwo\nthree")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let constraint = scroll.heightAnchor.constraint(equalToConstant: 0)
        scroll.addConstraint(constraint)
        coordinator.heightConstraint = constraint

        // No width ever reported: the height stays put.
        coordinator.remeasure()
        XCTAssertEqual(constraint.constant, 0)

        // The report feeds the same measurement path: the floor is the
        // sheet's minimum, and the content's measurement stands above it.
        coordinator.reportWidth(300)
        XCTAssertGreaterThanOrEqual(
            constraint.constant, CGFloat(4) * coordinator.lineHeight(of: MarkdownNoteEditorCoordinator.bodyFont)
        )
    }
}