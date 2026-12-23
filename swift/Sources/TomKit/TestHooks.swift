import Foundation

#if DEBUG
// Debug-only environment seams that let a UI test aim TOM at scratch space: a
// temp database directory, a loopback feed origin, and a launch seed. Every
// XCUITest launches the app with the first two set, so nothing it drives can
// reach the real `~/.tom` or the real internet. They exist only in debug
// builds — release TOM never reads them (`#if DEBUG` around the enum is what
// makes an accidental dependency a compile error there, not a silent hook).
public enum TestHooks {
    /// Directory to hold the `nitrite` store instead of `<home>/.tom`;
    /// created when the database opens if it is not there yet.
    public static var dbDirectory: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_DB_DIR"]
    }

    /// Origin (`http://127.0.0.1:PORT`) every feed URL's origin is swapped to
    /// before a request, path and query intact. The environment key wins when
    /// a launcher knows a port already; otherwise the app's own
    /// `TestFeedServer` answers through its port file — the app hosts its
    /// canned server because the XCUITest runner is sandboxed without
    /// `com.apple.security.network.server` and cannot bind a port at all.
    public static var feedBase: String? {
        if let base = ProcessInfo.processInfo.environment["TOM_TEST_FEED_BASE"] {
            return base
        }
        guard let directory = dbDirectory,
              let port = try? String(
                contentsOfFile: directory + "/" + TestFeedServer.portFileName,
                encoding: .utf8
              ),
              !port.isEmpty
        else { return nil }
        return "http://127.0.0.1:\(port)"
    }

    /// Canned answers for that server — `{"paths": {path: {"status"?,
    /// "body"?, "etag"?, "failFirst"?, "delayMs"?}}}`, parsed by TomKit's
    /// `TestFeedServer`. A launch
    /// that names a spec starts the server before the first frame; a spec
    /// that cannot be honoured is logged and skipped at the call site, the
    /// seed's NSLog-and-continue rule.
    public static var feedSpec: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_FEED_SPEC"]
    }

    /// Small JSON describing people, meetings, and feeds to populate the
    /// scratch database with at launch (see `TestSeed`). Deliberately *not*
    /// part of `enabled`, and *refused* without one: the app's launch hands
    /// this value to the service it already opened, so honouring a seed with
    /// no `TOM_TEST_DB_DIR` would write seed rows into the user's real
    /// database — a launch mistake, not a test mode to honour, so the
    /// answer here is nil and the seed never reaches a service at all
    /// (`HooksTests.testSeedHookRefusesWithoutScratchAndIsNeverAMode` pins
    /// both directions).
    public static var seedJSON: String? {
        guard dbDirectory != nil else { return nil }
        return ProcessInfo.processInfo.environment["TOM_TEST_SEED"]
    }

    /// Rail section the shell opens with, a `TomSection` rawValue ("search",
    /// "due", …). Family of the keys above: a launch seam, so a test can
    /// drive a detail's *first-frame* focus grant — the one grant this SDK
    /// lands, while every write after a programmatic navigation is refused
    /// (the release script's hook-absence proof walks this key alongside the
    /// others). Deliberately *not* part of `enabled`, for
    /// `seedJSON`'s reason: a word that names no section is ignored at the
    /// call site, and honouring an unknown word would be a launch mistake,
    /// not a test mode.
    public static var initialSection: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_SECTION"]
    }

    /// Month the Calendar screen opens on, `yyyy-MM` (read in
    /// `CalendarView`'s init; the release script's hook-absence proof walks
    /// this key alongside the others). Family of the keys above: a launch
    /// seam, so a test names *which* month its month-header walk starts from
    /// — the wall-clock month is no use as a fixture, it moves.
    /// Deliberately *not* part of `enabled`: a value naming no month is
    /// ignored at the call site with a log line, and honouring one would be
    /// a launch mistake, not a test mode (`initialSection`'s reason carried
    /// over).
    public static var calendarMonth: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_CALENDAR_MONTH"]
    }

    /// Directory the save/open panels open in. Family of the keys above: a
    /// launch seam, because the panel service remembers the last *committed*
    /// directory per client bundle id — witness: green2's dumps, where a
    /// fresh test's open panel opened in a directory a previous test's save
    /// panel had saved into, and a cancelled or stuck panel never updates
    /// the memory either. Without a seam here
    /// a UI test inherits whatever the last launch left, so a file it wrote
    /// this run may be several directories away from where the panel is
    /// looking. Deliberately *not* part of `enabled`: the panels work
    /// without it (a launch with no key opens wherever AppKit left them),
    /// and `seedJSON`'s reason applies — naming a directory no test can
    /// write to would be a launch mistake, not a test mode.
    public static var panelDirectory: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_PANEL_DIR"]
    }

    /// File the open panel opens with already selected. Sibling of the key
    /// above, and born of its witnesses: plain keystrokes reach the open panel
    /// only *sometimes* — green3's `app.typeText` of a file name selected its
    /// row and won the flow's refusal in one launch, and watched the same
    /// typing die in mid-air in four others of the very same run, and green2's
    /// ⇧G chord never raised a go-to sheet at all — while *element-targeted*
    /// typing at the save panel's name field never once failed. The open panel
    /// has no field of its own to aim such typing at, and its rows refuse
    /// hit-targeting: they report frames beyond their own dialog, so no click
    /// can reach them. A launched test therefore *names* its file: the panel opens on it
    /// selected, and the test presses the panel's real Open button — only the
    /// finger-selection is replaced by a launch fact; the URL grant the panel
    /// hands back and the app's read of the file are entirely real.
    /// Deliberately *not* part of `enabled`: naming a file that is not there
    /// would be a launch mistake, not a test mode — and the panel says so
    /// itself, with its Open button staying disabled, which is exactly the
    /// gate the launching test fails on. The mechanism is the panel's own
    /// public `directoryURL` handed the file itself — witnessed on this
    /// machine against a parent-only control: shown a file, the live panel
    /// reported its `url` on that file from its first moment; shown the
    /// directory alone, it reported none. The look-for-setter doors are both
    /// locked by AppKit (`setURL:` throws as internal API; `URLs` is not
    /// KVC-compliant), so the seam steers through the door that is open.
    public static var panelFile: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_PANEL_FILE"]
    }

    /// The recap mock's canned answer: `TOM_TEST_AI_RESPONSE` decodes as the
    /// recap JSON (`{"roses":…,"thorns":…,"helpNeeded":…}`) and hands it to
    /// the `MockNotesPolisher` the shell constructs. A malformed value is
    /// logged and skipped — the seed's NSLog-and-continue rule, never a
    /// crash. Unlike the keys above, this one *is* part of `enabled`:
    /// a launch that named the model's answer is a test launch too, the
    /// enabled set growing with the spec.
    public static var aiResponse: RecapSections? {
        guard let raw = ProcessInfo.processInfo.environment["TOM_TEST_AI_RESPONSE"] else {
            return nil
        }
        guard let data = raw.data(using: .utf8),
              let sections = try? JSONDecoder().decode(RecapSections.self, from: data)
        else {
            // The key only: the payload is the malformed value, and feeding
            // it through NSLog's format string would let a stray `%` in the
            // writer's answer eat the diagnostic.
            NSLog("TOM ignored a malformed TOM_TEST_AI_RESPONSE")
            return nil
        }
        return sections
    }

    /// Whether this process was launched as a test at all.
    public static var enabled: Bool {
        dbDirectory != nil || feedBase != nil || feedSpec != nil || aiResponse != nil
    }
}
#endif
