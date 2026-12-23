import Foundation

/// One home for the accessibility identifiers TOM's views put on screen.
///
/// These strings are the app's contract with its UI tests (and with assistive
/// technology), and the contract's other half — `RunnerUITests` — writes the
/// same strings as *literals* at each call site: a rename the tests cannot
/// see must fail a
/// test, not hide behind a shared import. The duplication is deliberate; drift
/// shows as a failing flow test, which is exactly where it should show.
///
/// Except where a group says otherwise, every string is long-standing tested
/// prose — the whole audit list transcribed here once so
/// callers reach for a constant instead of retyping (and mistyping) a key.
/// The parameterized forms bake an id or index into a fixed word —
/// `item-3`, `feed-2`, and their siblings.
internal enum TomIdentifiers {
    // New — the sidebar rail is this app's own shape, and the queue and people
    // screens historically carried no heading key (the search screen did, and
    // that one is carried verbatim below). `section-*` names the rows;
    // `due`/`people` name the detail headings.
    static let due = "due"
    static let people = "people"
    static let items = "items"
    static let sectionDue = "section-due"
    static let sectionItems = "section-items"
    static let sectionPeople = "section-people"
    // New — the Calendar plan's rail row, after Due and Items.
    static let sectionCalendar = "section-calendar"

    // The Settings window's two sidebar rows. The feeds screen lives in the
    // window, not the rail — `feeds` (the tab content's own screen id) is
    // the element tests wait for, the same string the screen always carried.
    static let settingsGeneral = "settings-general"
    static let settingsFeeds = "settings-feeds"

    // People, and the person form. `add-person` is New — the floating add
    // button was unkeyed; it is the people list's last Tab stop and ⌘N's
    // on-screen twin.
    static let addPerson = "add-person"
    static let addItem = "add-item"
    static let archivePerson = "archive-person"
    static let confirmArchive = "confirm-archive"
    static let editPerson = "edit-person"
    static let personEmail = "person-email"
    static let personName = "person-name"
    static let personNotes = "person-notes"
    static let personSave = "person-save"
    /// The series' start-day picker, visible only when the cadence is not none.
    static let personStarts = "person-starts"
    static let personTeam = "person-team"
    /// The series' time picker, visible only when the cadence is not none.
    static let personTime = "person-time"
    static let toggleArchived = "toggle-archived"
    static let unarchivePerson = "unarchive-person"

    // Meetings and action items.
    static let confirmDelete = "confirm-delete"
    static let delete = "delete"
    static let itemEdit = "item-edit"
    static let itemEditNote = "item-edit-note"
    static let itemEditSave = "item-edit-save"
    static let meetingNotes = "notes"
    // New — the three newer note fields on the record and edit screens.
    // `meetingNotes` keeps its string: renaming it would churn every UI test
    // for no behavior.
    static let meetingRoses = "roses"
    static let meetingThorns = "thorns"
    static let meetingHelpNeeded = "help-needed"
    static func meetingField(key: String) -> String {
        switch key {
        case "roses": meetingRoses
        case "thorns": meetingThorns
        case "help_needed": meetingHelpNeeded
        case "other_notes": meetingNotes
        default: "meeting-field:\(key)"
        }
    }
    static let schemaWarning = "schema-warning"
    /// The record/edit sheet's in-body validation sentence — a refused save's
    /// guard text, drawn red inside the sheet: the published banners ride over
    /// the window beneath the modal, so a refusal spoken only through the
    /// queue is invisible while the sheet is up.
    static let validationError = "validation-error"
    static let schemaPath = "schema-path"
    // New — the viewer's two toolbar buttons, named by screen so no walk
    // report collides with the editor's `save`/`cancel` (the `eventEditEntry`
    // precedent: the same string for two stops lets `focus` stop at the wrong
    // one).
    static let meetingViewEdit = "meeting-view-edit"
    static let meetingViewDone = "meeting-view-done"
    // New — the viewer's in-body email row's two doors, screen-named like
    // the viewer's toolbar keys: the recap email's exposure re-scope moved
    // them out of the toolbar group (the macOS footer paints one button per
    // slot, and the group's second button never painted) and the draft sheet
    // died with its `recap-*` keys.
    static let meetingViewEmail = "meeting-view-email"
    static let meetingViewCopy = "meeting-view-copy"
    // New — the editor's cleanup button, screen-named for the same reason:
    // always drawn, grayed with its reason caption when the model is
    // unavailable.
    static let meetingEditPolish = "meeting-edit-polish"
    static let pickDate = "pick-date"
    static let pickTime = "pick-time"
    static let recordMeeting = "record-meeting"
    static let meetingSave = "save"
    static let summary = "summary"
    static let duration = "duration"
    static let channel = "channel"

    // Calendar feeds. `add-feed` is New — the add form used to be drawn
    // inline on the feeds screen; the button that opens its sheet is the
    // walk's first stop there. The feeds screen now lives in the Settings
    // window's Feeds tab.
    static let addFeed = "add-feed"
    static let feeds = "feeds"
    static let feedIcs = "feed-ics"
    static let feedInterval = "feed-interval"
    /// The General tab's email field — the recap's CC address.
    static let userEmail = "user-email"
    /// The General tab's Obsidian section: the on/off switch, and — only
    /// while the export is on — the folder row, the choose door, and the
    /// re-sync button.
    static let obsidianEnabled = "obsidian-enabled"
    static let obsidianFolder = "obsidian-folder"
    static let obsidianChooseFolder = "obsidian-choose-folder"
    static let obsidianSyncNow = "obsidian-sync-now"
    static let feedKind = "feed-kind"
    static let feedLabel = "feed-label"
    static let feedProblem = "feed-problem"
    static let feedSource = "feed-source"
    static let refreshAll = "refresh-all"
    static let sync = "sync"

    // Calendar — the month screen. `calendar-title` names the month header
    // (its AX value is the month+year a person reads); prev/next are the
    // header's walk stops. The day cells' keys are parameterized below.
    static let calendarTitle = "calendar-title"
    static let calendarPrev = "calendar-prev"
    static let calendarNext = "calendar-next"
    // New — the chip's details popover, its Edit door, and the Assign-person
    // popup an unassigned event's popover carries (Review Focus 4's in-place
    // fix). `calendar-event-details` rides the popover's summary leaf: on a
    // macOS popover an identifier on the content root overwrites every leaf's
    // own (witnessed in an AX dump), so the key that names the open popover
    // sits on the one line it always shows, and the leaves keep their keys.
    static let eventDetails = "calendar-event-details"
    static let eventEdit = "event-edit"
    static let eventAssign = "event-assign"

    // New — the calendar sheets' controls (Task 8): the add sheet's person,
    // date and time pickers beside its Save, and the edit sheet's own set.
    static let eventPerson = "event-person"
    static let eventDate = "event-date"
    static let eventTime = "event-time"
    /// The add sheet's Repeats picker — Never saves one event, the cadences
    /// write the person's series instead.
    static let eventRepeats = "event-repeats"

    /// The chip popover's per-day doors: the recurring kind's three (cancel
    /// the day, move the occurrence, edit the series) and the local kind's
    /// cancel. One popover is open at a time, so plain keys — the walk
    /// report is where the per-event ids live.
    static let eventCancelDay = "event-cancel-day"
    static let eventMove = "event-move"
    static let eventEditSeries = "event-edit-series"
    static let eventCancel = "event-cancel"

    /// The move sheet's date picker and its Save.
    static let moveEventDate = "move-event-date"
    static let moveEventSave = "move-event-save"

    /// The series sheet's pickers and its Save. Its cadence picker is not a
    /// walk stop, and carries no key, on the pickers' long-standing ruling.
    static let seriesStart = "series-start"
    static let seriesTime = "series-time"
    static let seriesSave = "series-save"

    static let addEventSave = "add-event-save"
    static let editEventPerson = "edit-event-person"
    static let editEventDate = "edit-event-date"
    static let editEventStart = "edit-event-start"
    static let editEventEnd = "edit-event-end"
    static let editEventSave = "edit-event-save"
    // New, walk-only — like the sheets' long-standing "cancel" report, no
    // visible control carries these: `add-today` is the day-click door the
    // debug walk stands in for (no synthesized mouse reaches window contents),
    // and the per-event entry is that event's edit-sheet door. The edit entry
    // deliberately does NOT reuse `event-edit` — that id belongs to the
    // popover's own Edit… button, and a walk report reading the same string
    // for two different stops would let `focus` stop at the wrong one.
    static let addToday = "add-today"
    static func eventEditEntry(_ eventId: Int64) -> String { "event-edit-\(eventId)" }

    /// The per-day doors' walk-report ids, one per event — the walk report
    /// must name each stop uniquely, the `eventEditEntry` precedent.
    static func eventCancelDayEntry(_ eventId: Int64) -> String { "cancel-day-\(eventId)" }
    static func eventMoveEntry(_ eventId: Int64) -> String { "move-\(eventId)" }
    static func eventEditSeriesEntry(_ eventId: Int64) -> String { "edit-series-\(eventId)" }
    static func eventCancelEntry(_ eventId: Int64) -> String { "cancel-event-\(eventId)" }

    // Search, and the backup commands. `search` is New — the search
    // screen historically carried only `query` (there was no screen-level key);
    // it names the live screen for the shell's swap test, which waits for
    // the deep link to show a screen and for the next deep link to hide it.
    static let query = "query"
    static let search = "search"
    static let export = "export"
    static let exportMeetings = "export-meetings"
    // The export sheet: the range switch, the two pickers, and Export —
    // plus the walk's two value stops, the `addToday` precedent (no visible
    // control carries them: a `DatePicker` has no editable leaf for the
    // walk to stand on, and the walk needs stops that say "the range was
    // set" without a mouse).
    static let exportRange = "export-range"
    static let exportFrom = "export-from"
    static let exportTo = "export-to"
    static let exportGo = "export-go"
    static let rangeRecentWeek = "range-recent-week"
    static let rangeAncient = "range-ancient"
    static let restoreBackup = "restore-backup"
    static let restoreConfirm = "restore-confirm"
    static let restoreDialog = "restore-dialog"
    static let undoRestore = "undo-restore"

    // New, debug-only — the debug walk's report line (see `AppModel`'s router):
    // an invisible text on a walking screen whose value names the stop the
    // walk points at, so a test can read *where the walk stands* even though
    // this SDK refuses to let a split detail hold real keyboard focus after a
    // programmatic navigation.
    static let focusReport = "focus-report"

    // New — nothing here times out: the queue's banners live until pressed
    // away, so they need a name, and every one of
    // them carries this leaf on its dismissal button.
    static let reportDismiss = "report-dismiss"

    // New — the cannot-load recovery screen's three doors.
    static let recoveryRetryBackup = "recovery-retry-backup"
    static let recoveryInitialize = "recovery-initialize"
    static let recoveryImport = "recovery-import"

    // Parameterized keys — the long-standing interpolations, id- and index-keyed.
    static func archived(personId: Int64) -> String { "archived-\(personId)" }
    // New — a month-grid cell's key, riding the cell container. Built from
    // calendar *components* of the cell's local midnight rather than a
    // DateFormatter, so the id names the same local day the cell draws no
    // matter where it is formatted.
    static func calendarDay(_ day: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return String(format: "calendar-day-%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    // New — an event chip's key, named by the event id it draws. It rides the
    // chip *sibling* outside the promoted day-cell group, so a test finds the
    // chip by its own id while the cell still reads as one AX element.
    static func calendarEvent(_ id: Int64) -> String { "calendar-event-\(id)" }
    // New — the open-item buttons historically carried tooltips but no keys;
    // the detail walk and its tests need per-item handles, named after the
    // buttons.
    static func carryItem(itemId: Int64) -> String { "carry-item-\(itemId)" }
    static func completeItem(itemId: Int64) -> String { "complete-item-\(itemId)" }
    static func due(personId: Int64) -> String { "due-\(personId)" }
    // New — the Due row's Catch Up and Dismiss actions, named by person like
    // the row itself so the walk and flow tests can aim at one person's doors.
    static func catchUp(personId: Int64) -> String { "catch-up-\(personId)" }
    static func dismissDue(personId: Int64) -> String { "dismiss-due-\(personId)" }
    static func editItem(itemId: Int64) -> String { "edit-item-\(itemId)" }
    static func feed(feedId: Int64) -> String { "feed-\(feedId)" }
    static func item(index: Int) -> String { "item-\(index)" }
    static func meeting(meetingId: Int64) -> String { "meeting-\(meetingId)" }
    // New — active people rows historically carried no key (only archived
    // ones did); the flow tests find a row to fire it, so the row gets an id.
    static func person(personId: Int64) -> String { "person-\(personId)" }
    // New — sibling of the carry/complete handles: the pin button had a
    // tooltip only, and the detail's walk names its stop.
    static func pinItem(itemId: Int64) -> String { "pin-item-\(itemId)" }
    static func refresh(feedId: Int64) -> String { "refresh-\(feedId)" }
    // New — the item-row remove button historically carried a tooltip but no
    // key; the record sheet's walk and its tests need the per-row handle.
    static func removeItem(index: Int) -> String { "remove-item-\(index)" }
    static func reopen(itemId: Int64) -> String { "reopen-\(itemId)" }
    static func restore(personId: Int64) -> String { "restore-\(personId)" }
    // New — the search cards historically had no keys, only a tap gesture;
    // the debug walk and the search flow tests need a handle per hit, named
    // for the kind and the id.
    static func searchHitItem(itemId: Int64) -> String { "search-hit-item-\(itemId)" }
    static func searchHitMeeting(meetingId: Int64) -> String { "search-hit-meeting-\(meetingId)" }
    static func searchHitPerson(personId: Int64) -> String { "search-hit-person-\(personId)" }
}
