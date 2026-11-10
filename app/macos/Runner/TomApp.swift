import SwiftUI

/// The native TOM shell. The window holds a placeholder until the real root
/// view (Task 8) replaces it; the empty File-menu group is where the
/// TOMCommand-driven menus (Task 7) will live.
@main
struct TomApp: App {
    var body: some Scene {
        Window("TOM", id: "tom-main") {
            Text("TOM")
                .frame(minWidth: 720, minHeight: 560)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
