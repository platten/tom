import SwiftUI
import TomKit

/// The native TOM shell. The window holds a placeholder until the real root
/// view (Task 8) replaces it; the empty File-menu group is where the
/// TOMCommand-driven menus (Task 7) will live.
///
/// The shell opens its database at launch — the production path
/// (`openDefaultTom` against the real home), which the debug `TestHooks`
/// environment seams redirect when an XCUITest launches the app. AppModel
/// (Task 6) will own this service and the router behind it; until then the
/// shell holds it so the process really touches its database, which is what
/// the spike's environment-hook test observes.
@main
struct TomApp: App {
    let service: TomService?

    init() {
        do {
            service = try openDefaultTom(bridge: try Bridge.load())
        } catch {
            service = nil
            NSLog("TOM could not open its database: \(error)")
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
            CommandGroup(replacing: .newItem) {}
        }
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
