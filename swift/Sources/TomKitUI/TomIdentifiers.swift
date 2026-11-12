import Foundation

/// One home for the accessibility identifiers TOM's views put on screen.
///
/// These strings are the app's contract with its UI tests (and with assistive
/// technology), and the contract's other half — `RunnerUITests` — writes the
/// same strings as *literals* at each call site, the old-app discipline
/// (`find.byKey(const Key('…'))`): a rename the tests cannot see must fail a
/// test, not hide behind a shared import. The duplication is deliberate; drift
/// shows as a failing flow test, which is exactly where it should show.
///
/// Except where a group says otherwise, every string equals an old-app key from
/// the migrated app verbatim — the whole audit list transcribed here once so
/// later tasks reach for a constant instead of retyping (and mistyping) a key.
/// The parameterized forms are the old app's interpolations read literally:
/// `Key('item-$i')`, `Key('feed-${f.id}')`, and their siblings.
internal enum TomIdentifiers {
    // New — the old app had no sidebar rail to identify, and its queue and people
    // screens carried no heading key (its feeds and search screens did, and
    // those two are carried verbatim below). `section-*` names the rows;
    // `due`/`people` name the detail headings Tasks 9–10 will surround.
    static let due = "due"
    static let people = "people"
    static let sectionDue = "section-due"
    static let sectionPeople = "section-people"
    static let sectionFeeds = "section-feeds"
    static let sectionSearch = "section-search"

    // People, and the person form. `add-person` is New — live's FAB carried no
    // key; it is the people list's last Tab stop and ⌘N's on-screen twin.
    static let addPerson = "add-person"
    static let addItem = "add-item"
    static let archivePerson = "archive-person"
    static let confirmArchive = "confirm-archive"
    static let editPerson = "edit-person"
    // New — the old app's person screen led with an unkeyed back arrow; the detail
    // needs one the walk can park on and tests can fire on the way out.
    static let personBack = "person-back"
    static let personEmail = "person-email"
    static let personName = "person-name"
    static let personNotes = "person-notes"
    static let personSave = "person-save"
    static let personTeam = "person-team"
    static let toggleArchived = "toggle-archived"
    static let unarchivePerson = "unarchive-person"

    // Meetings and action items.
    static let confirmDelete = "confirm-delete"
    static let delete = "delete"
    static let itemEdit = "item-edit"
    static let itemEditSave = "item-edit-save"
    static let meetingNotes = "notes"
    static let pickDate = "pick-date"
    static let pickTime = "pick-time"
    static let recordMeeting = "record-meeting"
    static let meetingSave = "save"
    static let summary = "summary"
    static let duration = "duration"
    static let channel = "channel"

    // Calendar feeds.
    static let feeds = "feeds"
    static let feedIcs = "feed-ics"
    static let feedInterval = "feed-interval"
    static let feedKind = "feed-kind"
    static let feedLabel = "feed-label"
    static let feedProblem = "feed-problem"
    static let feedSource = "feed-source"
    static let refreshAll = "refresh-all"
    static let sync = "sync"

    // Search, and the backup commands. `search` is New — the old app's search
    // screen carried only `query` (there was no screen-level key to carry);
    // it names the live screen for the shell's swap test, which waits for
    // the deep link to show a screen and for the next deep link to hide it.
    static let query = "query"
    static let search = "search"
    static let export = "export"
    static let restoreBackup = "restore-backup"
    static let restoreConfirm = "restore-confirm"
    static let restoreDialog = "restore-dialog"
    static let undoRestore = "undo-restore"

    // New, debug-only — the debug walk's report line (see `AppModel`'s router):
    // an invisible text on a walking screen whose value names the stop the
    // walk points at, so a test can read *where the walk stands* even though
    // this SDK refuses to let a split detail hold real keyboard focus after a
    // programmatic navigation (the ledger's Task 10 spike rulings).
    static let focusReport = "focus-report"

    // New — the old app's snack bars timed out on their own and had no dismissal to
    // name; the queue's banners live until pressed away, and every one of
    // them carries this leaf on its dismissal button.
    static let reportDismiss = "report-dismiss"

    // Parameterized keys — the old app's interpolations, id- and index-keyed.
    static func archived(personId: Int64) -> String { "archived-\(personId)" }
    // New — live's open-item buttons carried tooltips but no keys; the detail
    // walk and its tests need per-item handles, named after the buttons.
    static func carryItem(itemId: Int64) -> String { "carry-item-\(itemId)" }
    static func completeItem(itemId: Int64) -> String { "complete-item-\(itemId)" }
    static func due(personId: Int64) -> String { "due-\(personId)" }
    static func editItem(itemId: Int64) -> String { "edit-item-\(itemId)" }
    static func feed(feedId: Int64) -> String { "feed-\(feedId)" }
    static func item(index: Int) -> String { "item-\(index)" }
    static func meeting(meetingId: Int64) -> String { "meeting-\(meetingId)" }
    // New — live's active people rows carried no key (only archived ones did);
    // the flow tests find a row to fire it, so the native row gets an id.
    static func person(personId: Int64) -> String { "person-\(personId)" }
    // New — sibling of the carry/complete handles: the pin button had a
    // tooltip only, and the detail's walk names its stop.
    static func pinItem(itemId: Int64) -> String { "pin-item-\(itemId)" }
    static func refresh(feedId: Int64) -> String { "refresh-\(feedId)" }
    // New — the old app's item-row remove button carried a tooltip but no key; the
    // record sheet's walk and its tests need the per-row handle.
    static func removeItem(index: Int) -> String { "remove-item-\(index)" }
    static func reopen(itemId: Int64) -> String { "reopen-\(itemId)" }
    static func restore(personId: Int64) -> String { "restore-\(personId)" }
    // New — the old app's search cards had no keys, only an `onTap`; the debug walk
    // and the search flow tests need a handle per hit, named for the kind
    // and the id.
    static func searchHitItem(itemId: Int64) -> String { "search-hit-item-\(itemId)" }
    static func searchHitMeeting(meetingId: Int64) -> String { "search-hit-meeting-\(meetingId)" }
    static func searchHitPerson(personId: Int64) -> String { "search-hit-person-\(personId)" }
}
