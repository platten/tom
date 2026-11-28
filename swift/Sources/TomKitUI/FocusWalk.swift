// The debug focus walk's one host. Everything in this file is debug-only,
// exactly like the ritual it replaces — a release binary never compiles a
// walk — while the FOCUS report sentence each screen renders stays each
// screen's own, because *where* it sits and *when* it yields (to a sheet, to
// the person form) is a per-view decision no shared host can make.

#if DEBUG
import SwiftUI
import TomKit

/// The ritual every focus-walking struct wrote out for itself, kept once:
/// park the logical pointer on the first stop and claim the walk while the
/// view is visible, release the claim when it goes away, and answer the two
/// ticks for the topmost claimer only — a hop advances the pointer one stop,
/// wrapping (a walked stop that vanished mid-walk wraps to the first,
/// PeopleView's long-standing rule), and an activation fires the walked
/// stop's real action through the view's own code.
///
/// The stops arrive as a function the view writes in its body, called at
/// appear and at every hop rather than frozen at body evaluation: an
/// `onChange` runs on the modifier instance of the latest body evaluation,
/// and its closure reads through to the live `@State` storage, so a hop —
/// and the appear-time park — sees exactly what the old per-view
/// `advanceWalk` saw by re-deriving `let stops = walkStops` at call time,
/// and what the old on-appear park saw by reading the list a synchronous
/// `reload()` had just filled (DueView and PeopleView load their rows in
/// `onAppear` before parking; a stops value captured at body evaluation
/// would park on the pre-load snapshot and shift every row walk by one
/// stop).
///
/// The two closures are stored only here — on the modifier, which
/// SwiftUI rebuilds at every body evaluation, so they live exactly as long
/// as the `onChange` closures they replace and die with the view — never in
/// the model, where the debug router's comment records that a closure
/// escaping there would move a pointer in a stale copy of a value-type view.
/// Reading through the captured copy is not that trap: `@State` reads
/// dereference the live storage the copy shares, which is how the per-view
/// on-appear and `onChange` closures always read their fresh lists.
///
/// A hop over an empty list answers "no stop" rather than letting a modulo
/// answer a crash — DueView's ruling, generalized: on the due screen the
/// list is genuinely empty when nothing is due and nothing waits to undo,
/// and on every other screen the first stop is static and the guard never
/// runs.
@MainActor
struct FocusWalkModifier<Stop: Hashable>: ViewModifier {
    let model: AppModel
    /// The window this walk belongs to — the main window's screens claim
    /// for the main window, the Settings window's claim for the Settings
    /// window — so a walk in one window never shadows the walk in the
    /// other. A sheet claims for the window it sits in.
    let scope: AppModel.TestFocusScope
    let stops: () -> [Stop]
    @Binding var walked: Stop?
    /// The claim this view took on the model's walk router, written here —
    /// not kept in a private `@State` — so the view's own report line can
    /// know whether it is the topmost claimer and hide itself when another
    /// view's walk owns the pointer (the main window's screen while the
    /// Settings window's Feeds tab is up, or a sheet over a screen).
    @Binding var token: UUID?
    let activate: (Stop) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Runs after the content's own `onAppear` has fully finished
                // — so where a screen loads synchronously there (DueView,
                // PeopleView), this park reads the loaded list, as the old
                // in-`onAppear` park did.
                walked = stops().first
                token = model.claimTestFocus(scope)
            }
            .onDisappear {
                if let token { model.releaseTestFocus(token) }
                token = nil
            }
            .onChange(of: model.testFocusTick) { _, _ in
                guard let token, model.isTestFocusOwner(token) else { return }
                let stops = stops()
                guard !stops.isEmpty else { walked = nil; return }
                let index = walked.flatMap { stops.firstIndex(of: $0) } ?? -1
                walked = stops[(index + 1) % stops.count]
            }
            .onChange(of: model.testActivateTick) { _, _ in
                guard let token, model.isTestFocusOwner(token) else { return }
                if let walked { activate(walked) }
            }
    }
}

extension View {
    /// Hosts the debug focus walk on this view — the park, claim, release,
    /// and the two tick answers of `FocusWalkModifier`. Call sites are
    /// themselves `#if DEBUG`, because in release there is no walk to host,
    /// and pass their stops as a call — `{ walkStops }` — so every hop and
    /// the park derive them fresh. The `scope` names the window the walk
    /// belongs to (`.main` for the main window's screens, `.settings` for
    /// the Settings window's, including the Add Feed sheet that sits in it):
    /// the router honors a walk only while its window is the window the test
    /// is driving. The `token` binding is the view's own record of the claim
    /// it took, so the view can gate its report line on being the walk's
    /// topmost claimer.
    @MainActor
    func focusWalk<Stop: Hashable>(
        model: AppModel,
        scope: AppModel.TestFocusScope,
        stops: @escaping () -> [Stop],
        walked: Binding<Stop?>,
        token: Binding<UUID?>,
        activate: @escaping (Stop) -> Void
    ) -> some View {
        modifier(FocusWalkModifier(
            model: model,
            scope: scope,
            stops: stops,
            walked: walked,
            token: token,
            activate: activate
        ))
    }
}

/// The one sentence the walk reports with: `FOCUS <stop identifier>` names
/// where the walk stands and `FOCUS none` where it stands nowhere — the
/// words every `focus-report` reader in the UI suite matches byte for byte.
func focusReport(_ identifier: String?) -> String {
    "FOCUS \(identifier ?? "none")"
}
#endif
