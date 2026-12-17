import SwiftUI
import TomKit

/// The Excel export's sheet: the door both entrances open (the toolbar
/// button and the menu leaf behind ⌘⇧E set `exportSheetPresented`), and
/// the optional date range lives here. The switch off is everything, as
/// before — the flow runs with no range and the workbook is the whole
/// database. The switch on opens From at 30 days ago and To at today,
/// fresh every open, and the pickers cap at today: a future day is
/// unreachable through the picker, and the core re-checks anyway — the
/// gate below stands while the range is reversed, with Export shut, and
/// its sentence is the core's own.
///
/// Cancel dismisses silently: nothing was attempted, unlike the save
/// panel's cancel where a file choice was already faced. Export follows
/// the restore sheet's order — dismiss first, then run the flow.
///
/// The debug walk drives it like every other sheet: stops for the switch,
/// the two pickers, the walk's two value stops (the `addToday` precedent —
/// a `DatePicker` has no editable leaf for the walk to stand on, so the
/// walk carries stops that say "the range was set" without a mouse), then
/// Cancel and Export.
@MainActor
struct ExportMeetingsSheet: View {
    private let model: AppModel

    @Environment(\.dismiss) private var dismiss
    /// The range switch — off is everything, as before.
    @State private var restricted = false
    /// Held as full instants; the gate and the core both compare days.
    @State private var from = Date()
    @State private var to = Date()
    @FocusState private var focused: Stop?
    #if DEBUG
    /// Where the walk stands; the sheet claims above the shell and
    /// releases on dismiss, exactly as the calendar sheets do.
    @State private var walkedStop: Stop?
    /// The walk claim this sheet took — the report line gates on being the
    /// topmost claimer, so the line never outlives another screen's walk.
    @State private var walkToken: UUID?
    #endif

    #if DEBUG
    /// Whether this sheet owns the walk — its claim is the topmost on the
    /// model's stack — so its report line can draw itself.
    private var isWalkOwner: Bool {
        walkToken != nil && model.isTestFocusOwner(walkToken!)
    }
    #endif

    /// The walk's stops in body order: the switch, the two pickers, the
    /// walk's two value stops, then the sheet's Cancel and Export.
    private enum Stop: Hashable {
        case range, from, to, recentWeek, ancient, cancel, go
    }

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        FormSheet(title: "Export 1:1s") {
            Section {
                Toggle("Restrict to a date range", isOn: Binding(
                    get: { restricted },
                    set: { setRestricted($0) }
                ))
                .accessibilityIdentifier(TomIdentifiers.exportRange)
                .focusable()
                .focused($focused, equals: .range)
                if restricted {
                    // Capped at today: the last selectable day is today, so
                    // a future day is unreachable through the picker — and
                    // the core re-checks anyway, whatever reaches it.
                    DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier(TomIdentifiers.exportFrom)
                        .focusable()
                        .focused($focused, equals: .from)
                    DatePicker("To", selection: $to, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier(TomIdentifiers.exportTo)
                        .focusable()
                        .focused($focused, equals: .to)
                    // Not a hidden condition: the reason Export is dead,
                    // said — the record and edit sheets' own pattern.
                    if let reason = Self.rangeGate(from: from, to: to) {
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier(TomIdentifiers.validationError)
                    }
                }
            }
        } hidden: {
            #if DEBUG
            // The sheet's report line while it owns the walk — same shape
            // and same clear-foreground invisibility as every walking view.
            if isWalkOwner {
                Text(focusReport(walkedStop.map { stopIdentifier($0) }))
                    .foregroundStyle(.clear)
                    .accessibilityIdentifier(TomIdentifiers.focusReport)
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    cancel()
                }
                .keyboardShortcut(.cancelAction)
                .focused($focused, equals: .cancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Export") {
                    export()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(TomIdentifiers.exportGo)
                .disabled(restricted && Self.rangeGate(from: from, to: to) != nil)
                .focused($focused, equals: .go)
            }
        }
        .onAppear {
            focused = .range
        }
        #if DEBUG
        // The walk parks on the sheet's first declared stop — the logical
        // twin of the real focus the line above asks AppKit for.
        .focusWalk(model: model, scope: AppModel.TestFocusScope.main, stops: { Self.walkStops }, walked: $walkedStop, token: $walkToken) { stop in
            activate(stop)
        }
        #endif
    }

    /// The switch's one door: turning it on always initializes the range —
    /// From 30 days ago, To today, fresh every open — and the walk's stops
    /// run the same code. Turning it off keeps the held dates; they simply
    /// stop being sent (the flow passes nil while the switch is off).
    private func setRestricted(_ on: Bool) {
        restricted = on
        if on {
            from = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            to = Date()
        }
    }

    /// The gate: the core's own sentence for a reversed range, and the
    /// core's own day-only comparison — the pickers hold times within the
    /// day, and hours never reverse it.
    static func rangeGate(from: Date, to: Date) -> String? {
        let calendar = Calendar.current
        return calendar.startOfDay(for: from) > calendar.startOfDay(for: to)
            ? "The start date is after the end date"
            : nil
    }

    /// The restore sheet's order: the sheet has already gone (dismiss
    /// first), and only then the flow — the optional range rides as wire
    /// days, nil while the switch is off.
    private func export() {
        dismiss()
        TomRootView.runExportMeetingsXlsx(
            model: model,
            from: restricted ? CalendarDay(localDate: from) : nil,
            to: restricted ? CalendarDay(localDate: to) : nil
        )
    }

    /// Backing out is silent here: nothing was attempted, so there is no
    /// sentence to report — the save panel's "Export cancelled" is a
    /// different fact (a file choice was already faced).
    private func cancel() {
        dismiss()
    }

    #if DEBUG
    /// The seven stops, in body order; static and never empty.
    private static let walkStops: [Stop] = [.range, .from, .to, .recentWeek, .ancient, .cancel, .go]

    private func stopIdentifier(_ stop: Stop) -> String {
        switch stop {
        case .range: TomIdentifiers.exportRange
        case .from: TomIdentifiers.exportFrom
        case .to: TomIdentifiers.exportTo
        case .recentWeek: TomIdentifiers.rangeRecentWeek
        case .ancient: TomIdentifiers.rangeAncient
        case .cancel: "cancel"
        case .go: TomIdentifiers.exportGo
        }
    }

    /// The stop's real action: the switch toggles through the same code its
    /// button runs, the pickers take the caret, the two value stops set the
    /// range the way the walk stands in for a mouse (a recent week that
    /// covers recent 1:1s; an ancient window that covers none), Cancel
    /// closes, and Export runs the flow.
    private func activate(_ stop: Stop) {
        switch stop {
        case .range:
            setRestricted(!restricted)
        case .from:
            focused = .from
        case .to:
            focused = .to
        case .recentWeek:
            setRestricted(true)
            from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
            to = Date()
        case .ancient:
            setRestricted(true)
            from = Calendar.current.date(byAdding: .day, value: -400, to: Date()) ?? Date()
            to = Calendar.current.date(byAdding: .day, value: -390, to: Date()) ?? Date()
        case .cancel:
            cancel()
        case .go:
            export()
        }
    }
    #endif
}