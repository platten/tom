import AppKit
import SwiftUI
import TomKit

// The native note editor: one editable surface per field where the source
// is typed and everything else is rendered in place. The interaction is
// Edmund's — style the original characters, visually conceal inactive
// delimiters instead of deleting them — over a standard TextKit 2 text
// view, with attribute-only storage edits inside guarded batches. The
// string in storage is always the raw Markdown: styling never touches it,
// copy/paste act on it, undo walks it, and the binding publishes it.
//
// The split of duties is deliberate. `MarkdownLivePresentation` decides
// *what* to paint (a pure plan over the source); this file decides *how*
// the view keeps the caret honest while painting it:
//
// - The line under the caret — and every line a selection touches — shows
//   literal source; everything else renders. Focus, caret motion, and
//   selection changes restyle; drag selection and marked (IME) text defer
//   the restyle so glyphs cannot move under the pointer or the marked
//   text.
// - Presentation updates are attribute-only, registered in no undo, and
//   publish nothing back through the binding. A genuine external change
//   (Polish Wording, the initial load) replaces the string once, clamps
//   the selection to a character boundary, clears that field's stale undo,
//   and never echoes the change back.
// - Tab and Shift-Tab hand focus back to the sheet's focus state; Escape,
//   Cancel, and Save keep their existing sheet behavior untouched.

/// A markdown-aware note editor for the 1:1 sheets: native multiline
/// editing with live inline presentation, sized by the owning sheet's
/// line bounds. One instance per schema field; the field's label and
/// identifier live on the native text view, where VoiceOver and the UI
/// suite can reach them.
struct MarkdownNoteEditor: NSViewRepresentable {
    @Binding var text: String
    /// The field's spoken label — VoiceOver reads it.
    var label: String
    /// The accessibility identifier the UI suite queries.
    var identifier: String
    /// Whether the sheet believes this field holds focus.
    var isFocused: Bool
    /// Focus truth flowing back: the text view became (or resigned) first
    /// responder. The sheet reports it into its `focused` state and must
    /// not clear a newer target on a late resignation.
    var onFocusChange: (Bool) -> Void
    /// The raw Markdown flowing back on every native text change — the
    /// binding's only write path.
    var onTextChange: (String) -> Void = { _ in }
    /// Tab (or Shift-Tab) was pressed inside the field — the sheet moves
    /// focus to the next (previous) stop and answers whether it handled
    /// it. An unhandled Tab falls through to the text view.
    var onTab: ((Bool) -> Bool)? = nil
    /// A one-shot request to select the field's whole content — the edit
    /// sheet's walk whole-selection, applied as an explicit request rather
    /// than a selection binding replayed on every update. Changing the
    /// token re-selects.
    var selectAllToken: UUID? = nil
    /// Height bounds in lines; the editor measures wrapped content between
    /// them and grows with the text, scrolling past the ceiling.
    var minLines: Int = 4
    var maxLines: Int? = nil

    func makeCoordinator() -> MarkdownNoteEditorCoordinator {
        MarkdownNoteEditorCoordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = MarkdownNoteScroll()
        // The scroll view's own width report: SwiftUI does not guarantee an
        // updateNSView pass after the first layout, so a field whose width
        // arrives late — or changes with the window — feeds its own
        // measurement. Weak: the coordinator holds the height constraint,
        // which holds the scroll view, which would close a cycle here.
        scroll.onWidthReport = { [weak coordinator] width in
            coordinator?.reportWidth(width)
        }
        scroll.documentView = coordinator.textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        let constraint = scroll.heightAnchor.constraint(equalToConstant: coordinator.initialHeight)
        constraint.priority = .required
        scroll.addConstraint(constraint)
        coordinator.heightConstraint = constraint
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(
            text: text, label: label, identifier: identifier, isFocused: isFocused,
            selectAllToken: selectAllToken, minLines: minLines, maxLines: maxLines,
            width: nsView.bounds.width,
            onTextChange: onTextChange, onFocusChange: onFocusChange, onTab: onTab
        )
    }
}

/// The scroll view half: reports its own width changes back to the
/// coordinator. SwiftUI does not guarantee an updateNSView pass after the
/// first layout, so without this a field whose width arrives late would
/// keep the height it first measured. The report is deferred out of the
/// layout pass — remeasuring re-enters the text system, which must not
/// happen mid-layout.
final class MarkdownNoteScroll: NSScrollView {
    var onWidthReport: ((CGFloat) -> Void)?

    override func setFrameSize(_ newValue: NSSize) {
        super.setFrameSize(newValue)
        guard newValue.width != reportedWidth else { return }
        reportedWidth = newValue.width
        let width = newValue.width
        DispatchQueue.main.async { [weak self] in self?.onWidthReport?(width) }
    }

    private var reportedWidth: CGFloat = 0
}

/// The text view's half of the editor: focus reporting, drag tracking,
/// Tab interception, and the decoration pass (bullets and rules draw over
/// the concealed markers — never characters inserted into storage).
final class MarkdownNoteTextView: NSTextView {
    weak var coordinator: MarkdownNoteEditorCoordinator?
    /// True between a drag's first movement and its release — the restyle
    /// waits it out so glyphs cannot move under the pointer.
    var isDragging = false

    /// Undo scoped to this field alone: the override intercepts every
    /// registration NSTextView makes, so an external replacement can clear
    /// stale undo without touching other fields' history.
    private let fieldUndoManager = UndoManager()
    override var undoManager: UndoManager? { fieldUndoManager }

    func clearUndo() { fieldUndoManager.removeAllActions() }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.focusDidChange(focused: true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.focusDidChange(focused: false) }
        return resigned
    }

    override func mouseDragged(with event: NSEvent) {
        isDragging = true
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if isDragging {
            isDragging = false
            coordinator?.dragEnded()
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (modifiers.isEmpty || modifiers == .function), event.charactersIgnoringModifiers == "\t" {
            if let onTab = coordinator?.onTab, onTab(event.modifierFlags.contains(.shift)) { return }
        }
        super.keyDown(with: event)
    }

    // The macOS text system runs an automatic-capitalization pass after a
    // paragraph break: it rewrites already-typed text with a case-only change
    // through here, and `isAutomaticTextReplacementEnabled` does not gate it.
    // Raw Markdown in, raw Markdown out — block that pass. A real user change
    // is an insertion (empty range) or replaces the current selection; the
    // automatic pass replaces unselected text case-only.
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        if let repl = replacementString, range.length > 0, !hasMarkedText() {
            let sel = selectedRange
            // The two ranges overlap iff each starts before the other ends.
            let touchesSelection = NSMaxRange(sel) > range.location && sel.location < NSMaxRange(range)
            if !touchesSelection {
                let existing = (string as NSString).substring(with: range)
                if repl != existing, repl.caseInsensitiveCompare(existing) == .orderedSame {
                    return false
                }
            }
        }
        return super.shouldChangeText(in: range, replacementString: replacementString)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        coordinator?.drawDecorations()
    }
}

/// The editor's brain: owns the text view, caches the presentation plan
/// per distinct source, and applies it in guarded batches. Everything the
/// tests need to observe lives here — the reveal set, the deferral
/// predicate, the external-replacement path — so the suite can drive the
/// real view without a window.
@MainActor
final class MarkdownNoteEditorCoordinator: NSObject, NSTextViewDelegate {
    let textView: MarkdownNoteTextView

    // Sheet-provided state, refreshed on every update.
    var onTextChange: (String) -> Void = { _ in }
    var onFocusChange: (Bool) -> Void = { _ in }
    var onTab: ((Bool) -> Bool)?

    var heightConstraint: NSLayoutConstraint?

    // Test seam: stand in for the marked range without driving an input
    // method from XCTest.
    var markedRangeOverride: NSRange?

    private var latestText = ""
    private var pendingExternalText: String?
    private var applyingExternal = false
    private var cachedSource: String?
    private var cachedPlan: [MarkdownLiveLine] = []
    private var plan: [MarkdownLiveLine] = []
    private var lastRevealed: Set<Int> = []
    private var hasFocus = false
    private var deferredRestyle = false
    private var deferredRemeasure = false
    private var lastWidth: CGFloat = 0
    private var appliedSelectAllToken: UUID?
    /// The focus ask's retry budget — bounded so a grant that never lands
    /// (a window that never becomes key, a view that never attaches) stops
    /// asking instead of looping forever. Holding the slot resets it.
    private var focusAskCountdown = 0
    /// Stale-replay guard: the text values this editor has seen — the value
    /// it started from plus everything it published. While the editor is
    /// mid-edit the binding lags the live content, and a render carrying an
    /// already-seen value is that lag, not a genuine external change.
    /// Applying such a lag would clobber the live edit and scramble the
    /// cursor, so `update` skips it.
    private var knownTexts: Set<String> = []
    private var hasUserEdited = false
    private var hasSeededStartingText = false

    var initialHeight: CGFloat {
        CGFloat(max(minLinesForMeasurement, 1)) * lineHeight(of: Self.bodyFont)
    }

    /// The sheet's line bounds — internal so the suite can pin the
    /// measurement between them without driving a full update.
    var minLinesForMeasurement = 4
    var appliedMaxLines: Int?

    override init() {
        let view = MarkdownNoteTextView()
        textView = view
        super.init()
        view.coordinator = self
        view.delegate = self
        Self.configure(view)
    }

    /// The text view's plain-text configuration: raw Markdown in, raw
    /// Markdown out — copy and cut act on the storage string, spelling and
    /// native editing behave like the SwiftUI fields this replaces, and
    /// undo is scoped to this field alone.
    static func configure(_ textView: MarkdownNoteTextView) {
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = true
        // Raw Markdown in, raw Markdown out: no smart quotes, dashes, or
        // automatic capitalization rewriting what was typed. The SwiftUI
        // TextEditor this replaces does none of that on macOS.
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude
        )
        textView.font = bodyFont
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.string = ""
        textView.typingAttributes = baseAttributes
    }

    // MARK: - The sheet's updates

    func update(
        text: String, label: String, identifier: String, isFocused: Bool,
        selectAllToken: UUID?, minLines: Int, maxLines: Int?, width: CGFloat,
        onTextChange: @escaping (String) -> Void,
        onFocusChange: @escaping (Bool) -> Void,
        onTab: ((Bool) -> Bool)?
    ) {
        self.onTextChange = onTextChange
        self.onFocusChange = onFocusChange
        self.onTab = onTab
        minLinesForMeasurement = minLines
        latestText = text

        textView.setAccessibilityLabel(label)
        textView.setAccessibilityIdentifier(identifier)

        // The starting value seeds the stale-replay guard.
        if !hasSeededStartingText {
            knownTexts.insert(text)
            hasSeededStartingText = true
        }

        // A genuine external change — the initial load, Polish Wording —
        // replaces the string once. A pending replacement (deferred while
        // a composition was marked) re-checks the binding before applying.
        // While the editor is mid-edit the binding lags the live content; a
        // render carrying an already-seen value is that lag, not an external
        // change, so it is skipped rather than clobbering the edit.
        if text != textView.string || pendingExternalText != nil {
            let deferredReplacement = pendingExternalText != nil
            pendingExternalText = nil
            if !deferredReplacement && hasUserEdited && knownTexts.contains(text) {
                // Lagging binding — the editor's content stands.
            } else {
                applyExternal(text)
            }
        }

        // Remeasure only on content/font/width/bounds changes.
        if width > 0, width != lastWidth {
            lastWidth = width
            remeasure()
        }
        if minLines != minLinesForMeasurement || maxLines != appliedMaxLines {
            minLinesForMeasurement = minLines
            appliedMaxLines = maxLines
            remeasure()
        }

        // Request AppKit focus for the field the walk granted. The ask
        // chains its own retries: SwiftUI's focus bookkeeping can run
        // after this update pass and take the first-responder slot back,
        // and a window that is not yet key refuses keyboard focus — the
        // UI harness grants key *after* activation. Each updateNSView
        // while the field is focused and unfocused renews the budget;
        // the chain stops the moment the view holds the slot.
        if isFocused, textView.window?.firstResponder !== textView {
            focusAskCountdown = 8
            requestKeyboardFocus()
        }

        // The one-shot whole-selection request.
        if let token = selectAllToken, token != appliedSelectAllToken {
            appliedSelectAllToken = token
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: 0, length: length))
        }
    }

    /// Asks the text view for the first-responder slot and, when the ask
    /// does not land, repeats it a few times over the next runloop ticks.
    /// The window may not be attached yet, SwiftUI's bookkeeping may take
    /// the slot back after this pass, and a non-key window grants keyboard
    /// focus only once it becomes key — the harness's Take Key Window
    /// press lands after activation. The countdown bounds a grant that
    /// never lands; holding the slot resets it, so a later re-grant asks
    /// afresh.
    private func requestKeyboardFocus() {
        guard focusAskCountdown > 0 else { return }
        guard let window = textView.window else {
            // Not attached yet — a slow attach stays alive on the chain.
            focusAskCountdown -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.requestKeyboardFocus()
            }
            return
        }
        window.makeFirstResponder(textView)
        guard window.firstResponder === textView else {
            focusAskCountdown -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.requestKeyboardFocus()
            }
            return
        }
        // The slot is held — a later grant renews the budget afresh.
        focusAskCountdown = 0
    }

    /// Whether a composition is marked: a marked range only carries text
    /// when it has length — a headless view reports `{0, 0}`, and a
    /// length-zero marked range is no composition at all.
    private var hasMarkedText: Bool {
        let marked = textView.markedRange()
        return marked.location != NSNotFound && marked.length > 0
    }

    /// Replace the string once from outside: clamp the selection to a
    /// valid character boundary, clear stale undo for this field only, and
    /// never echo the change back. Deferred while a composition is marked —
    /// the binding is rechecked by the next update.
    func applyExternal(_ newText: String) {
        guard !applyingExternal else { return }
        guard markedRangeOverride == nil, !hasMarkedText else {
            pendingExternalText = newText
            return
        }
        applyingExternal = true
        let ns = newText as NSString
        let length = ns.length
        var selection = textView.selectedRange()
        selection.location = snap(SnapTarget(position: min(selection.location, length), in: ns))
        selection.length = snap(
            SnapTarget(position: min(selection.location + selection.length, length), in: ns)
        ) - selection.location
        textView.string = newText
        textView.clearUndo()
        textView.setSelectedRange(NSRange(location: selection.location, length: max(0, selection.length)))
        applyingExternal = false
        restyle()
        remeasure()
    }

    // MARK: - Delegate callbacks

    func textDidChange(_ notification: Notification) {
        guard !applyingExternal else { return }
        // Publish the raw string immediately; presentation follows.
        onTextChange(textView.string)
        // Record the published value for the stale-replay guard.
        hasUserEdited = true
        knownTexts.insert(textView.string)
        textView.typingAttributes = Self.baseAttributes
        if shouldDeferRestyling() {
            deferredRestyle = true
            deferredRemeasure = true
            return
        }
        deferredRestyle = false
        deferredRemeasure = false
        restyle()
        remeasure()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        textView.typingAttributes = Self.baseAttributes
        if shouldDeferRestyling() {
            deferredRestyle = true
            return
        }
        deferredRestyle = false
        restyle()
    }

    // MARK: - Focus and drag bookkeeping

    func focusDidChange(focused: Bool) {
        hasFocus = focused
        onFocusChange(focused)
        if shouldDeferRestyling() {
            deferredRestyle = true
            return
        }
        deferredRestyle = false
        restyle()
    }

    func dragEnded() {
        flushDeferred()
    }

    private func flushDeferred() {
        guard deferredRestyle || deferredRemeasure else { return }
        guard !shouldDeferRestyling() else { return }
        deferredRestyle = false
        if deferredRemeasure {
            deferredRemeasure = false
            remeasure()
        }
        restyle()
    }

    /// Restyling waits for drag selection and IME composition to end, so
    /// glyphs cannot move under the pointer or the marked text.
    func shouldDeferRestyling() -> Bool {
        if textView.isDragging { return true }
        if let override = markedRangeOverride { return override.location != NSNotFound }
        return hasMarkedText
    }

    // MARK: - Presentation

    /// Which logical lines show literal source: the caret's line, every
    /// line a selection touches, and the end-of-buffer insertion line —
    /// while the field has focus. A selection ending at the start of the
    /// next line leaves that next line rendered. Without focus, nothing is
    /// revealed.
    static func revealedLineIndices(
        lines: [MarkdownLiveLine], sourceLength: Int, selectedRange: NSRange, hasFocus: Bool
    ) -> Set<Int> {
        guard hasFocus else { return [] }
        var revealed: Set<Int> = []
        let selectionEnd = selectedRange.location + selectedRange.length
        for (index, line) in lines.enumerated() {
            let lineEnd = line.range.location + line.range.length
            if selectedRange.location < lineEnd, line.range.location < selectionEnd {
                revealed.insert(index)
            }
        }
        if selectedRange.location == sourceLength, !lines.isEmpty {
            revealed.insert(lines.count - 1)
        }
        return revealed
    }

    private func computeRevealed() -> Set<Int> {
        Self.revealedLineIndices(
            lines: plan, sourceLength: textView.string.utf16.count,
            selectedRange: textView.selectedRange(), hasFocus: hasFocus
        )
    }

    /// Apply the plan to the storage — attribute-only, in one guarded
    /// batch, in no undo. A changed source forces the full pass (offsets
    /// moved); caret and focus changes take the diff pass, touching only
    /// the lines whose revealed state changed.
    func restyle() {
        let source = textView.string
        var fullPass = false
        if source != cachedSource {
            cachedSource = source
            cachedPlan = MarkdownLivePresentation.plan(for: source)
            fullPass = true
        }
        plan = cachedPlan
        guard let storage = textView.textStorage else { return }
        let revealed = computeRevealed()
        storage.beginEditing()
        if fullPass {
            storage.setAttributes(Self.baseAttributes, range: NSRange(location: 0, length: storage.length))
            for (index, line) in plan.enumerated() where !revealed.contains(index) {
                applyLine(line, to: storage)
            }
        } else {
            for index in lastRevealed.subtracting(revealed) where plan.indices.contains(index) {
                applyLine(plan[index], to: storage)
            }
            for index in revealed.subtracting(lastRevealed) where plan.indices.contains(index) {
                storage.setAttributes(Self.baseAttributes, range: plan[index].range)
            }
        }
        storage.endEditing()
        lastRevealed = revealed
        textView.needsDisplay = true
    }

    /// One line's presentation: the paragraph geometry (inset or hang),
    /// the secondary ink, the heading font over the content, the inline
    /// styles, and — last, so they win over anything beneath — the
    /// concealments.
    func applyLine(_ line: MarkdownLiveLine, to storage: NSTextStorage) {
        if let inset = line.inset {
            let style = NSMutableParagraphStyle()
            style.headIndent = inset
            style.firstLineHeadIndent = inset
            storage.addAttribute(.paragraphStyle, value: style, range: line.range)
        } else if let hanging = line.hangingPrefix, hanging.length > 0 {
            let style = NSMutableParagraphStyle()
            style.headIndent = measureWidth(of: hanging)
            style.firstLineHeadIndent = 0
            storage.addAttribute(.paragraphStyle, value: style, range: line.range)
        }
        for range in line.secondaryRanges {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
        }
        if let level = line.headingLevel, let content = line.contentRange {
            storage.addAttribute(.font, value: Self.headingFont(level: level), range: content)
        }
        for style in line.styles {
            storage.addAttributes(
                Self.attributes(for: style, headingLevel: line.headingLevel), range: style.range
            )
        }
        for range in line.concealments {
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: range)
            if line.concealmentStyle == .shrink {
                storage.addAttribute(.font, value: Self.shrinkFont, range: range)
            }
        }
    }

    /// The bullets and rules, drawn over the concealed markers and rule
    /// syntax — revealed lines keep their source bare. The text view is a
    /// standard TextKit 1 view on macOS, so the view's own layout manager
    /// answers the geometry: fragment rects in container coordinates,
    /// shifted by the container origin into view coordinates. A future
    /// stack swap degrades quietly — the decorations skip, nothing breaks.
    func drawDecorations() {
        guard let layoutManager = textView.layoutManager,
            let container = textView.textContainer
        else { return }
        let origin = textView.textContainerOrigin
        for (index, line) in plan.enumerated() {
            guard !lastRevealed.contains(index),
                let decoration = line.decoration,
                let anchor = line.decorationAnchor
            else { continue }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: anchor, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            switch decoration {
            case .bullet:
                // The marker's own box — the bullet sits where the marker
                // was, at the line's vertical center.
                let markerRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
                    .offsetBy(dx: origin.x, dy: origin.y)
                guard markerRect.height > 0 else { continue }
                let glyph = "•" as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: Self.bodyFont, .foregroundColor: NSColor.secondaryLabelColor,
                ]
                let size = glyph.size(withAttributes: attributes)
                glyph.draw(
                    at: NSPoint(x: markerRect.minX, y: markerRect.midY - size.height / 2),
                    withAttributes: attributes
                )
            case .rule:
                var effectiveGlyphRange = NSRange()
                let fragment = layoutManager.lineFragmentRect(
                    forGlyphAt: glyphRange.location, effectiveRange: &effectiveGlyphRange
                ).offsetBy(dx: origin.x, dy: origin.y)
                guard fragment.height > 0 else { continue }
                let width = max(0, fragment.width - 2)
                let path = NSBezierPath(
                    rect: NSRect(x: fragment.minX, y: fragment.midY - 0.5, width: width, height: 1)
                )
                NSColor.separatorColor.setFill()
                path.fill()
            }
        }
    }

    // MARK: - Measurement

    /// The layout width of a hanging prefix — where wrapped list content
    /// aligns. The prefix is indent, marker, and the space between, all at
    /// body font, so the measurement is honest.
    func measureWidth(of range: NSRange) -> CGFloat {
        let prefix = (textView.string as NSString).substring(with: range)
        return (prefix as NSString).size(withAttributes: [.font: Self.bodyFont]).width
    }

    /// A font's natural line height — the view's own layout manager answers,
    /// the same source the text system uses; a font-metric fallback keeps
    /// measurement honest before the layout manager exists.
    func lineHeight(of font: NSFont) -> CGFloat {
        if let height = textView.layoutManager?.defaultLineHeight(for: font), height > 0 {
            return height
        }
        return max(1, font.ascender - font.descender)
    }

    /// The editor's height: every logical line measured at its own font
    /// (headings at heading size), clamped to the sheet's line bounds.
    /// Measurement runs at the body font's metrics — a bold-heavy line may
    /// wrap one line later than measured, and the scroll view catches it;
    /// the alternative is a clipped field.
    func measureHeight(lines: [MarkdownLiveLine], source: String, width: CGFloat) -> CGFloat {
        let bodyLine = lineHeight(of: Self.bodyFont)
        let floor = CGFloat(max(minLinesForMeasurement, 0)) * bodyLine
        let ceiling = appliedMaxLines.map { CGFloat($0) * bodyLine }
        guard width > 0 else { return floor }
        let nsSource = source as NSString
        var total: CGFloat = 0
        for line in lines {
            var length = line.range.length
            // The trailing newline would add a visual line of its own.
            if length > 0, nsSource.character(at: line.range.location + length - 1) == 10 {
                length -= 1
            }
            let text = nsSource.substring(with: NSRange(location: line.range.location, length: length))
            let font = line.headingLevel.map { Self.headingFont(level: $0) } ?? Self.bodyFont
            let lineHeight = lineHeight(of: font)
            if text.isEmpty {
                total += lineHeight
                continue
            }
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: .usesLineFragmentOrigin,
                attributes: [.font: font]
            )
            total += max(bounds.height, lineHeight)
        }
        return min(max(total, floor), ceiling ?? .infinity)
    }

    /// The scroll view's own width report — the same measurement path the
    /// update drives, for the widths that arrive without one.
    func reportWidth(_ width: CGFloat) {
        guard width > 0, width != lastWidth else { return }
        lastWidth = width
        remeasure()
    }

    func remeasure() {
        guard let constraint = heightConstraint, lastWidth > 0 else { return }
        let lines = plan.isEmpty ? MarkdownLivePresentation.plan(for: textView.string) : plan
        let height = measureHeight(lines: lines, source: textView.string, width: lastWidth)
        if abs(constraint.constant - height) > 0.5 {
            constraint.constant = height
        }
    }

    // MARK: - Fonts and attributes

    static var bodyFont: NSFont { NSFont.systemFont(ofSize: NSFont.systemFontSize) }
    /// Edmund's near-zero font: the character stays present for hit-testing
    /// and selection, and disappears visually under a clear foreground.
    static var shrinkFont: NSFont { NSFont.systemFont(ofSize: 1) }
    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor.labelColor]
    }

    /// The read view's heading hierarchy, mirrored in AppKit metrics:
    /// `.title2`, `.title3`, `.headline`, `.subheadline`, semibold.
    static func headingFont(level: Int) -> NSFont {
        let size: CGFloat
        switch level {
        case 1: size = 17
        case 2: size = 15
        case 3: size = 13
        default: size = 11
        }
        return NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    /// The attributes one inline style carries: the font (monospace for
    /// code, combined bold/italic traits over the line's base size), link
    /// color for a link label — a styled label, never a navigation target —
    /// and strikethrough ink.
    static func attributes(
        for style: MarkdownLiveStyle, headingLevel: Int?
    ) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [:]
        let size = headingLevel.map { headingFont(level: $0).pointSize } ?? bodyFont.pointSize
        if style.code {
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        } else {
            var traits: NSFontDescriptor.SymbolicTraits = []
            if style.bold { traits.insert(.bold) }
            if style.italic { traits.insert(.italic) }
            if traits.isEmpty {
                attributes[.font] = NSFont.systemFont(ofSize: size)
            } else {
                let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withSymbolicTraits(traits)
                attributes[.font] = NSFont(descriptor: descriptor, size: size) ?? NSFont.systemFont(ofSize: size)
            }
        }
        if style.link { attributes[.foregroundColor] = NSColor.linkColor }
        if style.strike {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = NSColor.labelColor
        }
        return attributes
    }

    // MARK: - Selection clamping

    struct SnapTarget {
        var position: Int
        let string: NSString
        init(position: Int, in string: NSString) {
            self.position = position
            self.string = string
        }
    }

    /// A position that never lands inside a surrogate pair: an emoji split
    /// by a clamp walks back to the pair's start, which is a boundary.
    private func snap(_ target: SnapTarget) -> Int {
        var position = target.position
        if position > 0 {
            let previous = target.string.character(at: position - 1)
            if previous >= 0xD800, previous <= 0xDBFF { position -= 1 }
        }
        return position
    }
}