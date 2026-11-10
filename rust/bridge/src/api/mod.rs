//! The API surface the Flutter app consumes.
//!
//! `Tom` is an opaque handle around `tom_core::Service`: Dart holds a pointer
//! and calls methods; the connection never crosses the wire. Everything is
//! `#[frb(sync)]` on purpose — every operation is a local SQLite transaction,
//! so blocking the platform thread costs microseconds and keeps the bridge
//! free of async-runtime plumbing.
//!
//! Errors come back as Dart exceptions carrying the anyhow message.
//!
//! DATE CONVENTION (chrono `NaiveDate` ↔ Dart `DateTime`): a date-only value
//! travels as UTC-midnight microseconds. Dart must *build* such values with
//! `DateTime.utc(y, m, d)` (encoding uses raw microseconds, so a local
//! midnight would land on the previous day in UTC+ zones); received date-only
//! values arrive at UTC midnight and read back correctly via their
//! `year/month/day` fields.

// Wire types are re-exported so the generated glue (`use crate::api::*`) can
// name them; codegen emits their codecs into `frb_generated.rs`.
pub use tom_core::domain::{
    ActionItem, Cadence, CalendarEvent, CalendarFeed, FeedSourceKind, ItemStatus, Meeting, Person,
};
pub use tom_core::service::{
    DueEntry, ImportReport, ItemHit, MeetingDraft, MeetingHit, PersonDraft, PersonHit,
    RestorePreview, RestoreReport, SearchResults, TableCounts,
};

use chrono::NaiveDate;
use flutter_rust_bridge::frb;

use tom_core::service::Service;

pub mod mirrors;

/// One feed's result from [`Tom::sync_feed`].
pub struct SyncOutcome {
    pub feed_id: i64,
    pub report: ImportReport,
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

/// Handle to an open TOM database. Dispose it when done (dropping in Rust).
#[frb(opaque)]
pub struct Tom {
    inner: Service,
}

#[frb(sync)]
impl Tom {
    /// In-memory database (tests, previews).
    pub fn open_in_memory() -> Result<Self, anyhow::Error> {
        Ok(Self {
            inner: Service::open_in_memory()?,
        })
    }

    /// File-backed database at `path` (created and migrated if missing).
    pub fn open_file(path: String) -> Result<Self, anyhow::Error> {
        Ok(Self {
            inner: Service::open_file(std::path::Path::new(&path))?,
        })
    }

    // People ----------------------------------------------------------------

    pub fn create_person(&self, draft: PersonDraft) -> Result<Person, anyhow::Error> {
        Ok(self.inner.create_person(&draft)?)
    }

    pub fn update_person(&self, id: i64, draft: PersonDraft) -> Result<Person, anyhow::Error> {
        Ok(self.inner.update_person(id, &draft)?)
    }

    pub fn get_person(&self, id: i64) -> Result<Person, anyhow::Error> {
        Ok(self.inner.get_person(id)?)
    }

    pub fn list_people(&self, include_archived: bool) -> Result<Vec<Person>, anyhow::Error> {
        Ok(self.inner.list_people(include_archived)?)
    }

    /// Id of a person by exact case-insensitive name, if any.
    pub fn find_person_by_name(&self, name: String) -> Result<Option<i64>, anyhow::Error> {
        Ok(self.inner.find_person_by_name(&name)?)
    }

    pub fn set_person_archived(&self, id: i64, archived: bool) -> Result<(), anyhow::Error> {
        Ok(self.inner.set_person_archived(id, archived)?)
    }

    // Meetings ----------------------------------------------------------------

    pub fn create_meeting(&self, draft: MeetingDraft) -> Result<Meeting, anyhow::Error> {
        Ok(self.inner.create_meeting(&draft)?)
    }

    pub fn get_meeting(&self, id: i64) -> Result<Meeting, anyhow::Error> {
        Ok(self.inner.get_meeting(id)?)
    }

    pub fn update_meeting(&self, meeting: Meeting) -> Result<Meeting, anyhow::Error> {
        Ok(self.inner.update_meeting(&meeting)?)
    }

    pub fn delete_meeting(&self, id: i64) -> Result<(), anyhow::Error> {
        Ok(self.inner.delete_meeting(id)?)
    }

    pub fn list_meetings(
        &self,
        person_id: i64,
        offset: i64,
        limit: i64,
    ) -> Result<Vec<Meeting>, anyhow::Error> {
        Ok(self.inner.list_meetings(person_id, offset, limit)?)
    }

    pub fn list_recent_meetings(&self, limit: i64) -> Result<Vec<Meeting>, anyhow::Error> {
        Ok(self.inner.list_recent_meetings(limit)?)
    }

    pub fn last_meeting_date(&self, person_id: i64) -> Result<Option<NaiveDate>, anyhow::Error> {
        Ok(self.inner.last_meeting_date(person_id)?)
    }

    // Action items ------------------------------------------------------------

    pub fn create_item(
        &self,
        person_id: i64,
        source_meeting_id: Option<i64>,
        text: String,
    ) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.create_item(person_id, source_meeting_id, &text)?)
    }

    pub fn get_item(&self, id: i64) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.get_item(id)?)
    }

    pub fn list_open_items(&self) -> Result<Vec<ActionItem>, anyhow::Error> {
        Ok(self.inner.list_open_items()?)
    }

    pub fn list_open_items_for_person(
        &self,
        person_id: i64,
    ) -> Result<Vec<ActionItem>, anyhow::Error> {
        Ok(self.inner.list_open_items_for_person(person_id)?)
    }

    /// Completed items, most recently done first — what the UI needs to show
    /// a reopen affordance.
    pub fn list_done_items_for_person(
        &self,
        person_id: i64,
    ) -> Result<Vec<ActionItem>, anyhow::Error> {
        Ok(self.inner.list_done_items_for_person(person_id)?)
    }

    pub fn open_item_count(&self, person_id: i64) -> Result<i64, anyhow::Error> {
        Ok(self.inner.open_item_count(person_id)?)
    }

    pub fn complete_item(&self, id: i64) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.complete_item(id)?)
    }

    pub fn reopen_item(&self, id: i64) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.reopen_item(id)?)
    }

    pub fn carry_item(&self, id: i64) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.carry_item(id)?)
    }

    pub fn set_item_pinned(&self, id: i64, pinned: bool) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.set_item_pinned(id, pinned)?)
    }

    pub fn edit_item_text(&self, id: i64, text: String) -> Result<ActionItem, anyhow::Error> {
        Ok(self.inner.edit_item_text(id, &text)?)
    }

    // Calendar ----------------------------------------------------------------

    /// Parse `ics_text` and upsert it under `(kind, source)`; throws if the
    /// ICS is invalid (nothing is written in that case).
    pub fn sync_feed(
        &self,
        label: String,
        kind: FeedSourceKind,
        source: String,
        ics_text: String,
        etag: Option<String>,
    ) -> Result<SyncOutcome, anyhow::Error> {
        let (feed_id, report) =
            self.inner.sync_feed(&label, kind, &source, &ics_text, etag.as_deref())?;
        Ok(SyncOutcome { feed_id, report })
    }

    /// Every configured feed, by label.
    pub fn list_feeds(&self) -> Result<Vec<CalendarFeed>, anyhow::Error> {
        Ok(self.inner.list_feeds()?)
    }

    /// Says "this feed's source was asked at `at`", whichever answer came back.
    /// The Dart fetcher writes the attempt bookkeeping it owns through this, and
    /// automatic refresh reads it out of `list_feeds` — so a machine that was
    /// off all week does not fetch everything the moment it starts, and an
    /// unreachable URL is not knocked on again until the interval is up.
    pub fn mark_feed_checked(
        &self,
        id: i64,
        at: chrono::DateTime<chrono::Utc>,
    ) -> Result<(), anyhow::Error> {
        Ok(self.inner.mark_feed_checked(id, at)?)
    }

    pub fn get_feed(&self, id: i64) -> Result<CalendarFeed, anyhow::Error> {
        Ok(self.inner.get_feed(id)?)
    }

    /// Minutes between the app's own checks of URL feeds, or `None` for "never on
    /// its own". A database nobody has chosen in answers the hour every earlier
    /// build used, so reading it cannot change what an existing installation does.
    pub fn feed_refresh_minutes(&self) -> Result<Option<i64>, anyhow::Error> {
        Ok(self.inner.feed_refresh_minutes()?)
    }

    /// Writes that choice for this installation. Throws on an interval outside the
    /// bounds, leaving the previous answer in place; `None` is "never", which is
    /// stored rather than deleted, so manual refresh keeps working either way.
    pub fn set_feed_refresh_minutes(&self, minutes: Option<i64>) -> Result<(), anyhow::Error> {
        Ok(self.inner.set_feed_refresh_minutes(minutes)?)
    }

    pub fn next_event_for_person(&self, person_id: i64) -> Result<Option<CalendarEvent>, anyhow::Error> {
        Ok(self.inner.next_event_for_person(person_id)?)
    }

    pub fn upcoming_events(&self, within_days: i64) -> Result<Vec<CalendarEvent>, anyhow::Error> {
        Ok(self.inner.upcoming_events(within_days)?)
    }

    // Search ------------------------------------------------------------------

    pub fn search(&self, query: String, limit: i64) -> Result<SearchResults, anyhow::Error> {
        Ok(self.inner.search(&query, limit)?)
    }

    // Due report --------------------------------------------------------------

    /// People due (or overdue) for a 1:1 as of `today` (a date-only value,
    /// see module docs). Soonest first.
    pub fn due_report(&self, today: NaiveDate) -> Result<Vec<DueEntry>, anyhow::Error> {
        Ok(self.inner.due_report(today)?)
    }

    // Backup ------------------------------------------------------------------

    /// The whole database as one JSON string. Returning text rather than a
    /// path keeps the bridge synchronous: the UI hands the string to a native
    /// save panel, which is where the user's file-system choice belongs.
    pub fn export_json(&self) -> Result<String, anyhow::Error> {
        Ok(self.inner.export_json()?)
    }

    /// What a backup file *would* write — counts and the stamp inside it — with
    /// nothing written anywhere. A file that is malformed, of another version,
    /// or refers to rows it does not contain fails here, so the user is never
    /// asked to confirm a restore that cannot happen.
    pub fn check_restore_json(&self, text: String) -> Result<RestorePreview, anyhow::Error> {
        Ok(self.inner.check_restore_json(&text)?)
    }

    /// What the live database holds right now: the other half of the
    /// confirmation, i.e. the rows a restore would erase.
    pub fn current_counts(&self) -> Result<TableCounts, anyhow::Error> {
        Ok(self.inner.current_counts()?)
    }

    /// Replaces every row with the backup's, in one transaction — either the
    /// database becomes what the file says, or it stays exactly as it was. What it
    /// was is written out first, and the report says where; a copy that cannot be
    /// written stops the restore.
    pub fn restore_json(&self, text: String) -> Result<RestoreReport, anyhow::Error> {
        Ok(self.inner.restore_json(&text)?)
    }

    /// Where the automatic pre-restore copy lives, when there is one to read back:
    /// the answer is one `stat`, so the home screen can ask on every refresh.
    pub fn restore_backup_path(&self) -> Option<String> {
        self.inner.restore_backup_path()
    }
}
