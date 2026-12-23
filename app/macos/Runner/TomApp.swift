import AppKit
import SwiftUI
import TomKit
import TomKitUI

/// The native TOM shell. The window holds the real split view (`TomRootView`:
/// sidebar destinations over a detail); the menu bar is `TomCommands`
/// — the commands declared once in `TomCommand`, read here and nowhere
/// rewritten. The status item (`TomStatusMenu`) is the app's anchor while no
/// window is open, and the one that owns the true Quit: closing the window
/// (or ⌘Q) keeps the process, the schedule and the notifier alive.
///
/// The shell opens its database at launch — the production path
/// (`openDefaultTom` against the real home), which the debug `TestHooks`
/// environment seams redirect when an XCUITest launches the app — and hands
/// it to the one lifetime object (`AppModel`) that owns the service,
/// the router, the feed schedule and the report stack. The shell holds it and
/// starts the schedule after everything else — the rule "start() is called
/// only from main" is exactly what keeps launched
/// behavior out of every view test: hooks make both the database redirect and
/// the schedule skip debug-only, so this call site carries no `#if`.
enum LoadOutcome {
    case loaded(AppModel)
    case failed(message: String, storeDirectory: URL)
}

@main
struct TomApp: App {
    @State private var model: AppModel?
    @State private var loadFailure: (message: String, storeDirectory: URL)?

    /// The quit model's AppKit half: ⌘Q closes the open windows and keeps
    /// the process; the status menu's Quit TOM is the one terminator (see
    /// `TomAppDelegate`).
    @NSApplicationDelegateAdaptor(TomAppDelegate.self) private var appDelegate

    init() {
        // AppKit instantiates the App object on the main thread — that is
        // what makes reaching the main-actor lifetime object from here
        // honest rather than a hop.
        let outcome = MainActor.assumeIsolated {
            do {
                let bridge = try Bridge.load()
                let service = try openDefaultTom(bridge: bridge)
                // A launched test's seed lands before the first frame — the
                // whole document is decoded before a single row is written
                // (`TestSeed`), so a malformed one leaves an empty database
                // and this log line, never a half-seeded one and a crash:
                // NSLog-and-continue, because the failing UI test is itself
                // the loud report, and a test harness that took the app down
                // would report less, not more.
                #if DEBUG
                if let seed = TestHooks.seedJSON {
                    do { try TestSeed.apply(seed, to: service, schemaDirectory: TestHooks.dbDirectory) }
                    catch { NSLog("TOM could not apply its test seed: \(error)") }
                }
                #endif
                #if DEBUG
                // The fetch tests' canned server runs HERE, inside the app —
                // the XCUITest runner is sandboxed without
                // `com.apple.security.network.server` and cannot bind a port
                // at all (its entitlements are Xcode-synthesized onto the
                // outer runner app; a test target's sign settings reach only
                // the `.xctest` bundle inside it), and the listener's code is
                // `#if DEBUG`: it exists only in the configuration the tests
                // build, and the shipping app cannot hear a port.
                // `start` blocks until the port is ready and writes the port
                // file before returning, so the fetcher's origin rewrite —
                // and the schedule started below, whose own hook rule reads
                // that same rewrite — answer from the first frame. A spec
                // that cannot be honoured is logged and skipped: the failing
                // UI test is the loud report (`TestSeed`'s rule carried
                // over), and a spec named without a scratch database is the
                // same launch mistake `seedJSON` refuses for.
                if let spec = TestHooks.feedSpec, let db = TestHooks.dbDirectory {
                    do {
                        try TestFeedServer.start(specJSON: spec, directory: URL(fileURLWithPath: db))
                    } catch {
                        NSLog("TOM could not start its test feed server: \(error)")
                    }
                }
                #endif
                #if DEBUG
                // The recap's polisher seam at the one production construction
                // site: a launch that named the model's answer gets the mock
                // carrying exactly it, everything else gets the real one.
                let notesPolisher: any MeetingNotesPolisher =
                    TestHooks.aiResponse.map { MockNotesPolisher(response: $0) } ?? SystemNotesPolisher()
                #else
                let notesPolisher: any MeetingNotesPolisher = SystemNotesPolisher()
                #endif
                let model = AppModel(bridge: bridge, service: service, notesPolisher: notesPolisher)
                #if DEBUG
                // A launched test may name the rail section the shell opens
                // with. The seam exists because a
                // section selected *here* is a first-frame value, and the
                // first-frame focus grant is the one grant this SDK lands
                // while every write after a programmatic navigation is
                // refused — so a search test
                // drives the field's autofocus by launching *into* search
                // rather than navigating to it. An unknown word is ignored
                // with a log line rather than honoured: naming no section is
                // a launch mistake, not a test mode (`TestHooks
                // .initialSection`'s reason carried to its call site).
                if let raw = TestHooks.initialSection {
                    if let section = TomSection(rawValue: raw) {
                        model.selection = section
                    } else {
                        NSLog("TOM ignored an unknown TOM_TEST_SECTION: \(raw)")
                    }
                }
                #endif
                // The shell's root claim: the floor under every screen's
                // claim. The router's last-claim-wins rule means a view that
                // claims a command answers it instead — and hands it back
                // when it goes away. The destination commands deep-link by
                // selecting their destination — the same move a row click
                // makes, because selection is the model's, not a route
                // pushed on top of it. Search's floor handler still selects
                // its row while any other screen is up; once the search
                // screen is up its own claim answers ⌘F with the caret
                // instead — exactly what the last-claim rule makes a swap
                // rather than a rewrite. Calendar Feeds deep-links the same
                // way — to the Settings window's Feeds tab — rather than to
                // a screen of its own. Every command is wired here, and
                // the floor answers ⌘R
                // with the home screen's own handler when no screen has
                // claimed the command. The claim
                // is never released — an application has one for its whole
                // life, and the router keeps it alive.
                _ = model.router.claim([
                    .addPerson: { model.presentPersonForm() },
                    .exportBackup: { TomRootView.runExportBackup(model: model) },
                    .exportMeetings: { TomRootView.runExportMeetingsXlsx(model: model) },
                    .restoreBackup: { TomRootView.runRestoreBackup(model: model) },
                    .undoRestore: { TomRootView.runUndoRestore(model: model) },
                    .search: {
                        model.selection = .search
                        model.requestSearchFocus()
                    },
                    .calendarFeeds: { model.openFeedsSettings() },
                    .refreshFeeds: { await model.refreshFeedsFromHome() },
                    .schedule1on1: { model.scheduleNew1on1() },
                ])
                // Started last: everything its first tick can touch is in place.
                model.startSchedule()
                return LoadOutcome.loaded(model)
            } catch {
                NSLog("TOM could not open its database: \(error)")
                return .failed(message: "\(error)", storeDirectory: Self.storeDirectory())
            }
        }
        switch outcome {
        case .loaded(let loaded): self._model = State(initialValue: loaded)
        case .failed(let message, let storeDirectory): self._loadFailure = State(initialValue: (message: message, storeDirectory: storeDirectory))
        }
    }

    static func storeDirectory() -> URL {
        #if DEBUG
        if let hook = TestHooks.dbDirectory {
            return URL(fileURLWithPath: hook, isDirectory: true)
                .appendingPathComponent("nitrite", isDirectory: true)
        }
        #endif
        let home = ProcessInfo.processInfo.environment["HOME"]
            ?? ProcessInfo.processInfo.environment["USERPROFILE"]
            ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent(".tom", isDirectory: true)
            .appendingPathComponent("nitrite", isDirectory: true)
    }

    var body: some Scene {
        Window("TOM", id: "tom-main") {
            if let model {
                TomRootView(model: model)
            } else if let failure = loadFailure {
                DatabaseRecoveryView(
                    message: failure.message,
                    storeDirectory: failure.storeDirectory,
                    onRecovered: { recovered in
                        loadFailure = nil
                        model = recovered
                    }
                )
            } else {
                Text("TOM could not open its database")
                    .frame(minWidth: 720, minHeight: 560)
            }
        }
        .windowResizability(.contentMinSize)
        // The month grid earns a bigger opening window than the smaller
        // screens do; the 720×560 content minimum (on TomRootView) stands —
        // the grid reflows within it.
        .defaultSize(width: 1024, height: 768)
        .commands {
            // Empty on purpose: without it File would hold a "New Window"
            // item TOM has no use for. "Close" stays — it is SwiftUI's own
            // File-menu item, and the permanent spike drives menus through
            // it; dropping it is a harness-owned decision, not this
            // menu's.
            CommandGroup(replacing: .newItem) {}
            TomCommands(model: model)
            #if DEBUG
            // The debug focus walk's two levers (`AppModel`'s router comment
            // tells why menus and not Tab and Return) plus the section jump
            // the queue test needs — rail clicks stay inert under automation, so
            // the queue test moves through a leaf that writes the very
            // `selection` the rail would. Gated on `TestHooks.enabled` as
            // well as `#if DEBUG`, so a debug build launched normally — with
            // no test hooks in its environment — shows no menu nobody asked
            // for, and a release build has none of it at all.
            if TestHooks.enabled {
                CommandMenu("TOM Test") {
                    Button("Focus Next") { model?.advanceTestFocus() }
                    Button("Activate Focused") { model?.advanceTestActivation() }
                    Button("Go to Due List") { model?.selection = .due }
                    // People with nobody selected — the list's own walk —
                    // which is also how a test leaves a person's detail now
                    // that the detail has no back arrow.
                    Button("Go to People") { model?.showPersonList() }
                    // The key-window re-grant the harness asks for when the
                    // session denies TOM its key window while still handing it
                    // the menu bar (forensics from a full-suite failure: deep
                    // in the run the launched app was frontmost — its menus
                    // owned the menu
                    // bar in the failure snapshot — yet no window of the
                    // process held keyboard focus, and re-activation from the
                    // runner's side, three offers of it, could not heal that).
                    // An app taking its own window is the move a user makes by
                    // clicking the window, and the only actor that reliably
                    // holds that lever is the app itself: `NSApp.activate`
                    // in-process plus `makeKeyAndOrderFront` on the window
                    // the test is driving — the Settings window while it is
                    // up (the feeds screen lives there), else the visible
                    // main window. The runner cannot reach it any other way —
                    // synthesized mouse events never enter window contents on
                    // this machine, and the menu leaf is the one press that
                    // does.
                    Button("Take Key Window") {
                        NSApp.activate(ignoringOtherApps: true)
                        // A sheet is up: the window that keys it is the sheet's
                        // parent — the sheet's content is the surface the test
                        // drives, and a form inside the sheet only holds
                        // keyboard focus while that parent is key (the pattern
                        // the single-window flow always used).
                        let sheetParent = NSApp.windows.first(where: {
                            $0.isVisible && $0.attachedSheet != nil
                        })
                        // Found by its scene id, not its title: the title
                        // follows the screen ("Due", a person's name). The
                        // Settings window has no declared id (the Settings scene
                        // carries none), so it is found by the system's own
                        // scene identifier — the window the feeds tests drive —
                        // and takes the key when a sheet is not up, else the
                        // main window.
                        let settings = NSApp.windows.first(where: {
                            $0.isVisible
                                && $0.identifier?.rawValue.hasPrefix("com_apple_SwiftUI_Settings") == true
                        })
                        if let window = sheetParent ?? settings ?? NSApp.windows.first(where: {
                            $0.isVisible
                                && $0.identifier?.rawValue.hasPrefix("tom-main") == true
                        }) {
                            window.makeKeyAndOrderFront(nil)
                        }
                    }
                }
            }
            #endif
        }
        // The app's preferences — the feed-check interval — and the feeds
        // screen, in the standard Settings window: the app menu's
        // "Settings…" and ⌘, open it, and SwiftUI owns both. Sized for the
        // Feeds tab — the picker alone never needed this room — and
        // resizable for a machine whose screen gives the list more than a
        // default can promise.
        Settings {
            if let model {
                SettingsView(model: model)
            }
        }
        .defaultSize(width: 700, height: 520)
        .windowResizability(.contentMinSize)
        // The status item: the app's anchor while no window is open, and the
        // one that owns the true Quit. The schedule and the notifier keep
        // ringing behind it — the whole point of the residency. Its mark is
        // the app icon's Duet colon as a monochrome template
        // (`tool/make_menubar_icon.swift`), so the bar carries the same mark
        // as the Dock and tints it like any system item.
        MenuBarExtra {
            TomStatusMenu(model: model)
        } label: {
            TomStatusLabel(model: model)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The status item's mark — and the one observer of `settingsOpenTick` that
/// outlives every window. `openFeedsSettings` bumps the tick; while the main
/// window is open `TomRootView` hears it and opens the Settings window, but
/// with the window closed the app lives on behind this status item and the
/// View menu's "Calendar Feeds…" leaf must still open it. This label view is
/// mounted for exactly as long as the app, so the tick is always heard.
/// `openSettings` is idempotent — when both doors hear the same bump, the
/// second call just brings the window that is already up.
private struct TomStatusLabel: View {
    let model: AppModel?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(nsImage: TomStatusMark.image)
            .accessibilityLabel("TOM")
            .onChange(of: model?.settingsOpenTick ?? -1) { _, _ in
                openSettings()
            }
    }
}

/// The status item's mark, flagged as a template so the bar tints it. The
/// catalog's own template intent reads back "automatic" for the monochrome
/// PNG on this toolchain (actool and assetutil both), which would leave the
/// mark black-on-black in dark mode; the flag here is the one place certain.
/// The pixels stay the tool's — one geometry, one home.
enum TomStatusMark {
    static var image: NSImage {
        let image = NSImage(named: "MenuBarMark") ?? NSImage()
        image.isTemplate = true
        return image
    }
}

/// The menu bar read from the one command declaration: every item takes its
/// title, help text and key from `TomCommand` — "writing them out twice is
/// how a menu ends up lying about the keys it answers",
/// and here there is no second writing at all: the buttons read the enum, so
/// a changed label or chord is a changed menu with nothing to keep in step.
///
/// The groups keep the separators as laid out: File makes a record — a
/// person or a scheduled 1:1 — then the two export doors, then the backup
/// pair and their undo; View says where you are looking, then how it got
/// there. Undo is the only item the app knows
/// it cannot honour without trying — greyed exactly while an undo copy
/// exists beside the database (see `CommandRouter.setAvailable` for why
/// everything else explains itself when reached instead of guessing grey).
private struct TomCommands: Commands {
    let model: AppModel?

    var body: some Commands {
        CommandGroup(after: .newItem) {
            commandButton(.addPerson)
            commandButton(.schedule1on1)
            Divider()
            commandButton(.exportBackup)
            commandButton(.exportMeetings)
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
    /// action starts one. A nil
    /// model means the launch never opened its database; the menu item is
    /// present and does nothing, the honest answer for a shell that is
    /// already broken in a way the log says out loud.
    private func fire(_ command: TomCommand) {
        fireTomCommand(command, from: model)
    }
}

/// The fire shape both menus share, for the reason `TomCommands.fire` gives:
/// menu actions may not be async, and the router's handlers are.
private func fireTomCommand(_ command: TomCommand, from model: AppModel?) {
    guard let model else { return }
    Task { await model.router.invoke(command) }
}

/// The status item's menu — the app's anchor while no window is open: Open
/// TOM, Schedule new 1:1, Start at Login, and the one true Quit. The window
/// actions fire the same declaration the app menu reads; the login toggle
/// rides `AppModel`'s seam, and the checkmark is the truth, not a promise —
/// a failed flip logs and re-reads on the next open. A nil model is the
/// broken shell's honest shape: the one item that needs the model is absent,
/// and the rest stand — none of them needs the database.
private struct TomStatusMenu: View {
    let model: AppModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open TOM") { openMainWindow() }
        if let model {
            Button("Schedule new 1:1") {
                // The window is the sheet's home: raise it before the command
                // routes, so a request from residency lands somewhere seen.
                openMainWindow()
                fireTomCommand(.schedule1on1, from: model)
            }
        }
        // Start at Login needs no database — the login item is the system's
        // truth — so it stands even in the broken shell, the one in-app
        // opt-out a failed database open would otherwise take away.
        Toggle("Start at Login", isOn: Binding(
            get: { (model?.launchAtLogin ?? SystemLaunchAtLogin()).isEnabled },
            set: { enabled in
                do { try (model?.launchAtLogin ?? SystemLaunchAtLogin()).setEnabled(enabled) }
                catch { NSLog("TOM could not change its login item: \(error)") }
            }
        ))
        Divider()
        Button("Quit TOM") { quitForReal() }
    }

    /// The window's door: activate, then the scene action, then the window
    /// the debug focus walk carries — so a closed window comes back and a
    /// live one focuses, either way the scene action alone behaves.
    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "tom-main")
        if let window = NSApp.windows.first(where: {
            $0.isVisible && $0.identifier?.rawValue.hasPrefix("tom-main") == true
        }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func quitForReal() {
        NSApp.terminate(nil)
    }
}

/// The quit model's AppKit half. The app menu's Quit item keeps its label
/// and its ⌘Q, but its action is re-bound here to the residency's: close the
/// open windows and keep the process — with no window open, ⌘Q terminates,
/// because the app is already "quit to the menu bar", so ⌘Q means get out.
/// The system's own termination — logout, restart, shutdown — keeps reaching
/// `terminate:` and is honored as it always was, and so is the status menu's
/// Quit TOM. Force quit is the exception: it bypasses `terminate:` and ends
/// the process outright — which the re-bind cannot intercept, and need not.
private final class TomAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Found by its ⌘Q, never by its label — the label follows the
        // bundle's name. Re-bound at launch, when SwiftUI has built the app
        // menu and before the first ⌘Q can arrive.
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        for item in appMenu.items
            where item.keyEquivalent == "q" && item.keyEquivalentModifierMask == .command {
            item.target = self
            item.action = #selector(tomUserQuit(_:))
        }
    }

    @objc private func tomUserQuit(_ sender: Any?) {
        if closeOpenWindows() { return }
        NSApp.terminate(nil)
    }

    /// Closes the open windows by scene identifier — never by title, which
    /// follows the screen — and reports whether any stood to close. A
    /// miniaturized window stands: it is an open window wearing a Dock
    /// button.
    private func closeOpenWindows() -> Bool {
        let scenes = ["tom-main", "com_apple_SwiftUI_Settings"]
        var closedAny = false
        for window in NSApp.windows
            where (window.isVisible || window.isMiniaturized)
                && scenes.contains { window.identifier?.rawValue.hasPrefix($0) == true } {
            window.close()
            closedAny = true
        }
        return closedAny
    }
}
