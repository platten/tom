import SwiftUI
import TomKit

/// The native TOM shell. The window holds a placeholder until the real root
/// view (Task 8) replaces it; the menu bar is `TomCommands` — the seven
/// commands declared once in `TomCommand`, read here and nowhere rewritten.
///
/// The shell opens its database at launch — the production path
/// (`openDefaultTom` against the real home), which the debug `TestHooks`
/// environment seams redirect when an XCUITest launches the app — and hands
/// it to the one lifetime object (`AppModel`, Task 6) that owns the service,
/// the router, the feed schedule and the report stack. The shell holds it and
/// starts the schedule after everything else, which is `main.dart`'s rule
/// ("start() is called only from main") kept as the thing that keeps launched
/// behavior out of every view test: hooks make both the database redirect and
/// the schedule skip debug-only, so this call site carries no `#if`.
@main
struct TomApp: App {
    let model: AppModel?

    init() {
        // AppKit instantiates the App object on the main thread — that is
        // what makes reaching the main-actor lifetime object from here
        // honest rather than a hop.
        model = MainActor.assumeIsolated {
            do {
                let bridge = try Bridge.load()
                let service = try openDefaultTom(bridge: bridge)
                let model = AppModel(bridge: bridge, service: service)
                // The shell's root claim: the floor under every screen's
                // claim. The router's last-claim-wins rule means a view that
                // claims a command answers it instead — and hands it back
                // when it goes away. These bodies are placeholders until the
                // tasks that own the work (Person form, Search, Feeds,
                // Export, Restore, Undo) replace them, each replacing only
                // its own body. The claim is never released — an application
                // has one for its whole life, and the router keeps it alive.
                let notWired = "not wired yet"
                _ = model.router.claim([
                    .addPerson: { model.publish(notWired) },
                    .exportBackup: { model.publish(notWired) },
                    .restoreBackup: { model.publish(notWired) },
                    .undoRestore: { model.publish(notWired) },
                    .search: { model.publish(notWired) },
                    .calendarFeeds: { model.publish(notWired) },
                    .refreshFeeds: { model.publish(notWired) },
                ])
                // Started last, as `main.dart` started it only after `runApp`.
                model.startSchedule()
                return model
            } catch {
                NSLog("TOM could not open its database: \(error)")
                return nil
            }
        }
    }

    var body: some Scene {
        Window("TOM", id: "tom-main") {
            SpikeProbes()
                .frame(minWidth: 720, minHeight: 560)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 700)
        .commands {
            // Empty on purpose: without it File would hold a "New Window"
            // item TOM has no use for. "Close" stays — it is SwiftUI's own
            // File-menu item, and the permanent spike drives menus through
            // it; dropping it is a harness-owned decision, not this
            // menu's.
            CommandGroup(replacing: .newItem) {}
            TomCommands(model: model)
        }
    }
}

/// The menu bar read from the one command declaration: every item takes its
/// title, help text and key from `TomCommand` — "writing them out twice is
/// how a menu ends up lying about the keys it answers" (`commands.dart`),
/// and here there is no second writing at all: the buttons read the enum, so
/// a changed label or chord is a changed menu with nothing to keep in step.
///
/// The groups mirror `commands.dart`'s separators: File makes a record, then
/// the two halves of the backup pair, then their undo; View says where you
/// are looking, then how it got there. Undo is the only item the app knows
/// it cannot honour without trying — greyed exactly while an undo copy
/// exists beside the database (see `CommandRouter.setAvailable` for why
/// everything else explains itself when reached instead of guessing grey).
private struct TomCommands: Commands {
    let model: AppModel?

    var body: some Commands {
        CommandGroup(after: .newItem) {
            commandButton(.addPerson)
            Divider()
            commandButton(.exportBackup)
            commandButton(.restoreBackup)
            Divider()
            commandButton(.undoRestore)
                // A launch that never opened its database is already logged;
                // the menu does not single undo out as the one item a broken
                // shell cannot honour.
                .disabled(!(model?.router.available(.undoRestore) ?? true))
        }
        CommandGroup(after: .sidebar) {
            commandButton(.search)
            Divider()
            commandButton(.calendarFeeds)
            commandButton(.refreshFeeds)
        }
    }

    /// One command as one button. The key comes from the declaration —
    /// `KeyEquivalent` prints an unmodified lowercase letter as a capital
    /// after ⌘ — and the keyless command (undo) simply goes without the
    /// modifier, because "no key" is exactly what has no `KeyEquivalent`.
    @ViewBuilder
    private func commandButton(_ command: TomCommand) -> some View {
        let button = Button(command.label) { fire(command) }
            .help(command.tooltip)
        if let key = command.key {
            button
                .keyboardShortcut(
                    KeyEquivalent(Character(key.lowercased())),
                    modifiers: command.shift ? [.command, .shift] : .command
                )
        } else {
            button
        }
    }

    /// Menu actions may not be async, and the router's handlers are — so the
    /// action starts one, exactly as the plan's wiring prescribes. A nil
    /// model means the launch never opened its database; the menu item is
    /// present and does nothing, the honest answer for a shell that is
    /// already broken in a way the log says out loud.
    private func fire(_ command: TomCommand) {
        guard let model else { return }
        Task { await model.router.invoke(command) }
    }
}

// HARNESS PROBES — the field, button and label exist only so the XCUITest
// spike (`RunnerUITests/SpikeTests.swift`) can prove typing and identifier
// tapping against a real element. They are not features: Task 8's real root
// view replaces this placeholder, and its smoke test takes over what these
// probes pin, at which point this view goes away.
//
// The @FocusState grant is probe scaffolding for the same reason, and its
// shape is a spike finding: under the runner no synthesized click hands a
// TextField keyboard focus (run 15) and keystrokes reach only the focused
// element (run 14), so the typing probe must focus through the platform's
// programmatic path — which is also how the real forms will focus their
// first field — and the grant must come after the scene has settled (an
// `onAppear` grant lands before anything can take it; run 13). The grant
// was exonerated for the tap failures by direct experiment (runs 21–22:
// removing it changed nothing) and stays because typing needs it.
//
// The button's `.defaultAction` shortcut encodes the spike's other finding:
// on this machine no synthesized mouse event ever reaches window contents
// (runs 16–23, every route: element and coordinate tap/click/press,
// element-targeted typeKey, raw CGEvents), while typed text and menu-bar
// clicks always arrive. So the button that proves "a control's action can
// be fired and the resulting UI change observed" is the one the keyboard
// channel can reach — the window's default action, which is how every real
// TOM form's primary button behaves too.
private struct SpikeProbes: View {
    @State private var name = ""
    @State private var status = "not tapped"
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            Text("TOM")
                .font(.largeTitle)
            TextField("name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
                .accessibilityIdentifier("spike-field")
                .focused($fieldFocused)
            Button("Spike button") { status = "tapped" }
                .accessibilityIdentifier("spike-button")
                .keyboardShortcut(.defaultAction)
            Text(status)
                .accessibilityIdentifier("spike-label")
            Spacer()
        }
        .padding()
        .task {
            // Delayed grant: onAppear can fire before the scene lets SwiftUI
            // hand out focus; spike probe, see comment above.
            try? await Task.sleep(for: .seconds(0.6))
            fieldFocused = true
        }
    }
}
