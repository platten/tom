import Foundation

#if DEBUG
// Debug-only environment seams that let a UI test aim TOM at scratch space: a
// temp database directory, a loopback feed origin, and a launch seed. Every
// XCUITest launches the app with the first two set, so nothing it drives can
// reach the real `~/.tom` or the real internet. They exist only in debug
// builds — release TOM never reads them (`#if DEBUG` around the enum is what
// makes an accidental dependency a compile error there, not a silent hook).
public enum TestHooks {
    /// Directory to hold `tom.db` instead of `<home>/.tom`; created when the
    /// database opens if it is not there yet.
    public static var dbDirectory: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_DB_DIR"]
    }

    /// Origin (`http://127.0.0.1:PORT`) every feed URL's origin is swapped to
    /// before a request, path and query intact. The environment key wins when
    /// a launcher knows a port already; otherwise the app's own
    /// `TestFeedServer` answers through its port file — the app hosts its
    /// canned server because the XCUITest runner is sandboxed without
    /// `com.apple.security.network.server` and cannot bind a port at all
    /// (the ledger's Task 14 ruling).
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
    /// "body"?, "etag"?}}}`, parsed by TomKit's `TestFeedServer`. A launch
    /// that names a spec starts the server before the first frame; a spec
    /// that cannot be honoured is logged and skipped at the call site, the
    /// seed's NSLog-and-continue rule.
    public static var feedSpec: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_FEED_SPEC"]
    }

    /// Small JSON describing people, meetings, and feeds to populate the
    /// scratch database with at launch (see `TestSeed`). Deliberately *not*
    /// part of `enabled`: a seed without a scratch database would aim at the
    /// real home, which is a launch mistake, not a test mode to honour.
    public static var seedJSON: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_SEED"]
    }

    /// Rail section the shell opens with, a `TomSection` rawValue ("search",
    /// "due", …). Family of the keys above: a launch seam, so a test can
    /// drive a detail's *first-frame* focus grant — the one grant this SDK
    /// lands, while every write after a programmatic navigation is refused
    /// (the ledger's Task 13 ruling; Task 19's hook-absence grep covers this
    /// key alongside the others). Deliberately *not* part of `enabled`, for
    /// `seedJSON`'s reason: a word that names no section is ignored at the
    /// call site, and honouring an unknown word would be a launch mistake,
    /// not a test mode.
    public static var initialSection: String? {
        ProcessInfo.processInfo.environment["TOM_TEST_SECTION"]
    }

    /// Whether this process was launched as a test at all.
    public static var enabled: Bool {
        dbDirectory != nil || feedBase != nil || feedSpec != nil
    }
}
#endif
