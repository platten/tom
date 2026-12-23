//! The service layer: owns the store, runs the ICS ingestion pipeline,
//! answers cadence questions ("who is due for a 1:1?"), and takes the whole
//! database out and back in again as JSON. This is the surface the M3
//! `tom-bridge` crate wraps; the repository modules stay thin data
//! access, and everything user-facing passes through here.

pub mod ics;
/// Computed, never stored: the series' occurrence generation lives here, and
/// the event reads below compose its output with the rows.
pub mod occurrences;
/// Not `pub mod`: a backup is read and applied only through the two service
/// calls below, so that "validated before anything is written" cannot be bypassed
/// by a caller that forgot to check first.
mod restore;
/// The Excel export of the saved 1:1s: one sheet per person, one row per
/// 1:1. Built in the core because the platform's UI layer has no xlsx
/// writer; the bytes cross the bridge base64-encoded.
mod xlsx;

pub use ics::parse_ics;
pub use restore::{BACKUP_VERSION, RestorePreview};
pub use crate::repository::calendar::ImportReport;
pub use crate::repository::meetings::MeetingDraft;
pub use crate::repository::people::PersonDraft;
pub use crate::repository::search::{ItemHit, MeetingHit, PersonHit, SearchResults};
pub use crate::repository::TableCounts;

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use chrono::{DateTime, Duration, Local, NaiveDate, Utc};
use chrono_tz::Tz;

use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::db::Store;
use crate::domain::{
    fmt_date, fmt_dt, ActionItem, CalendarEvent, CalendarFeed, Cadence, FeedSourceKind, Meeting,
    Person,
};
use crate::error::{Result, TomError};
use crate::repository::{self, calendar, items, meetings, people, search, settings, skips};
use crate::schema::Schema;

/// What a restore did: the rows it wrote, and where the copy of what it replaced
/// went. `None` for an in-memory database, which has no directory to keep one in
/// — and no reason to want one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RestoreReport {
    pub counts: TableCounts,
    /// Path of `RESTORE_SLOT`, written *before* the replace, so that the state a
    /// restore destroyed is one file read away. The app shows it, so the user
    /// knows where the thing they did not lose is.
    pub backup_path: Option<String>,
}

/// Name of the automatic pre-restore snapshot, kept in a `backups` folder beside
/// the database. Fixed rather than timestamped on purpose: it is the answer to
/// "what was here before the last replace", always the *last* one, and a fixed
/// name is what lets the app offer that without a file panel. The *when* lives
/// inside the file, where `export_json` already stamps it.
pub const RESTORE_SLOT: &str = "before-restore.json";

#[derive(Clone)]
pub struct Service {
    store: Arc<Mutex<Store>>,
    /// Where this database lives, when it is a file at all. Only a file database
    /// can keep a pre-restore snapshot: an in-memory one is gone with the process,
    /// so a copy written beside it would be a copy of nothing.
    path: Option<PathBuf>,
}

impl Service {
    /// Open an in-memory database; tests run through this.
    pub fn open_in_memory() -> Result<Self> {
        Ok(Self {
            store: Arc::new(Mutex::new(Store::open_in_memory()?)),
            path: None,
        })
    }

    /// Open a file-backed database at `path` — a *directory* holding the
    /// store's files, not a single file. The one-time legacy import runs off
    /// this path (see `repository::import`), marker-guarded, and the first
    /// launch writes the schema file beside the store (see
    /// `Schema::ensure_default_file`) so there is always a file to edit.
    ///
    /// A refused legacy import does not block the open: the app comes up
    /// without the import, and the refusal's reason is recorded in `meta`
    /// (`repository::import::legacy_refusal` reads it). Bricking the open
    /// over an unreadable old file would strand the user's *current*
    /// database behind the dead one.
    pub fn open_file(path: &Path) -> Result<Self> {
        match Store::open_file(path) {
            Ok(store) => Self::open_with_store(store, path),
            Err(original) => Self::recover_from_backup(path).map_err(|_| original),
        }
    }

    fn open_with_store(store: Store, path: &Path) -> Result<Self> {
        if let Err(e) = repository::import::import_legacy_if_present(&store) {
            // Best-effort: a failure to record the refusal must not become a
            // failure to open, so both halves are swallowed.
            let _ = repository::import::record_legacy_refusal(&store, &e.to_string());
        }
        // Heal the dangling `source_meeting_id` links stores written before
        // the meeting deletion learned to clear them still carry — an import
        // can bring them in too. One scan each way at open; once healed
        // there is nothing to find, and the write only runs when something
        // dangles. A failure here is real (the store cannot be made
        // consistent), so it propagates.
        repository::items::repair_dangling_source_links(&store)?;
        // First-launch layout: `schema.json` beside the store, holding the
        // built-in default. An existing file — edited or unusable — is never
        // rewritten, and a refusal to write here does not brick the open:
        // with no file the default schema applies, exactly as before.
        if let Some(dir) = path.parent() {
            let _ = Schema::ensure_default_file(&dir.join("schema.json"));
        }
        Ok(Self {
            store: Arc::new(Mutex::new(store)),
            path: Some(path.to_path_buf()),
        })
    }

    /// Restore `path` from its latest auto backup (falling back to
    /// `before-restore.json`) through a staging store, verify counts, then
    /// swap the staging directory into place. Used by `open_file` when the
    /// primary store fails to initialize.
    pub fn recover_from_backup(path: &Path) -> Result<Self> {
        let parent = path.parent().unwrap_or(Path::new("."));
        let dir = restore_dir(path);
        let mut candidates: Vec<PathBuf> = fs::read_dir(&dir).ok()
            .map(|entries| {
                entries
                    .filter_map(|e| e.ok())
                    .map(|e| e.path())
                    .filter(|p| {
                        p.file_name()
                            .and_then(|n| n.to_str())
                            .is_some_and(|n| n.starts_with("auto-") && n.ends_with(".json"))
                    })
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        candidates.sort();
        let backup_path = candidates.pop().or_else(|| {
            let slot = dir.join(RESTORE_SLOT);
            slot.exists().then(|| slot)
        });
        let Some(backup_path) = backup_path else {
            return Err(TomError::Io("no auto backup found to restore from".into()));
        };
        let text = fs::read_to_string(&backup_path).map_err(|e| {
            TomError::Io(format!("could not read backup {} ({e})", backup_path.display()))
        })?;
        let stamp = Utc::now().format("%Y%m%dT%H%M%S%.3f").to_string();
        let staging_parent = dir.join(format!("recovery-{stamp}"));
        fs::create_dir_all(&staging_parent).map_err(|e| TomError::Io(format!("could not create recovery staging ({e})")))?;
        let staging = staging_parent.join("nitrite");
        let staging_service = Self::open_fresh(&staging)?;
        let preview = staging_service.check_restore_json(&text)?;
        staging_service.restore_json(&text)?;
        let after = staging_service.current_counts()?;
        if after != preview.counts {
            staging_service.close();
            let _ = fs::remove_dir_all(&staging_parent);
            return Err(TomError::Io(format!(
                "recovery verification failed: expected {preview:?}, got {after:?}"
            )));
        }
        staging_service.close();
        let corrupt = parent.join(format!("nitrite.corrupt-{stamp}"));
        if path.exists() {
            fs::rename(path, &corrupt).map_err(|e| TomError::Io(format!("could not move corrupt database aside ({e})")))?;
        }
        if let Err(e) = fs::rename(&staging, path) {
            let _ = fs::rename(&corrupt, path);
            return Err(TomError::Io(format!("could not install recovered database ({e})")));
        }
        let _ = fs::remove_dir_all(&corrupt);
        let _ = fs::remove_dir_all(&staging_parent);
        Self::open_file(path)
    }

    /// Open a store without migration or recovery — staging only.
    fn open_fresh(path: &Path) -> Result<Self> {
        Ok(Self {
            store: Arc::new(Mutex::new(Store::open_file(path)?)),
            path: Some(path.to_path_buf()),
        })
    }

    /// Delete the store at `path` and open a fresh empty one.
    pub fn initialize_new(path: &Path) -> Result<Self> {
        if path.exists() {
            fs::remove_dir_all(path).map_err(|e| TomError::Io(format!("could not remove old database ({e})")))?;
        }
        Self::open_fresh(path)
    }

    /// Close the underlying store (used by recovery staging).
    pub fn close(&self) {
        let _ = self.store.lock().map(|s| s.close());
    }

    /// Writes a JSON backup after a successful mutation and keeps the latest
    /// two. A backup failure never fails the mutation — the data is already
    /// saved — so errors are swallowed here by design.
    fn backup_after_write(&self) {
        let Some(path) = self.path.as_deref() else { return };
        let Ok(text) = self.export_json() else { return };
        let dir = restore_dir(path);
        if fs::create_dir_all(&dir).is_err() { return; }
        let stamp = Utc::now().format("%Y%m%dT%H%M%S%.3f").to_string();
        let name = format!("auto-{stamp}.json");
        let tmp = dir.join(format!("{name}.tmp"));
        if fs::write(&tmp, &text).is_err() { return; }
        if fs::rename(&tmp, dir.join(&name)).is_err() {
            let _ = fs::remove_file(&tmp);
            return;
        }
        if let Ok(entries) = fs::read_dir(&dir) {
            let mut autos: Vec<PathBuf> = entries
                .filter_map(|e| e.ok())
                .map(|e| e.path())
                .filter(|p| {
                    p.file_name()
                        .and_then(|n| n.to_str())
                        .is_some_and(|n| n.starts_with("auto-") && n.ends_with(".json"))
                })
                .collect();
            autos.sort();
            if autos.len() > 2 {
                for old in &autos[..autos.len() - 2] {
                    let _ = fs::remove_file(old);
                }
            }
        }
    }

    /// Latest auto backup path, if any.
    pub(crate) fn latest_auto_backup(&self) -> Option<PathBuf> {
        let path = self.path.as_deref()?;
        let dir = restore_dir(path);
        let mut autos: Vec<PathBuf> = fs::read_dir(&dir).ok()?
            .filter_map(|e| e.ok())
            .map(|e| e.path())
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.starts_with("auto-") && n.ends_with(".json"))
            })
            .collect();
        autos.sort();
        autos.pop()
    }

    /// A panic inside one call must not brick the database: the lock is
    /// recovered from a poisoned guard and the store keeps serving. A write
    /// interrupted mid-transaction rolls back with its Nitrite session, so
    /// the files stay in a state the next open can read.
    pub(crate) fn store(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    // People ----------------------------------------------------------------

    pub fn create_person(&self, draft: &PersonDraft) -> Result<Person> {
        let r = people::create(&self.store(), draft);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn update_person(&self, id: i64, draft: &PersonDraft) -> Result<Person> {
        let r = people::update(&self.store(), id, draft);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn get_person(&self, id: i64) -> Result<Person> {
        people::get(&self.store(), id)
    }

    pub fn list_people(&self, include_archived: bool) -> Result<Vec<Person>> {
        people::list(&self.store(), include_archived)
    }

    pub fn find_person_by_name(&self, name: &str) -> Result<Option<i64>> {
        people::find_by_name(&self.store(), name)
    }

    pub fn set_person_archived(&self, id: i64, archived: bool) -> Result<()> {
        let r = people::set_archived(&self.store(), id, archived);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    // Meetings ----------------------------------------------------------------

    pub fn create_meeting(&self, draft: &MeetingDraft) -> Result<Meeting> {
        let r = meetings::create_with_items(&self.store(), draft);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn get_meeting(&self, id: i64) -> Result<Meeting> {
        meetings::get(&self.store(), id)
    }

    pub fn update_meeting(&self, meeting: &Meeting) -> Result<Meeting> {
        let r = meetings::update(&self.store(), meeting);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn delete_meeting(&self, id: i64) -> Result<()> {
        let r = meetings::delete(&self.store(), id);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn list_meetings(&self, person_id: i64, offset: i64, limit: i64) -> Result<Vec<Meeting>> {
        meetings::list_for_person(&self.store(), person_id, offset, limit)
    }

    pub fn list_recent_meetings(&self, limit: i64) -> Result<Vec<Meeting>> {
        meetings::list_recent(&self.store(), limit)
    }

    pub fn last_meeting_date(&self, person_id: i64) -> Result<Option<NaiveDate>> {
        meetings::last_meeting_date(&self.store(), person_id)
    }

    // Action items ------------------------------------------------------------

    pub fn create_item(
        &self,
        person_id: i64,
        source_meeting_id: Option<i64>,
        text: &str,
    ) -> Result<ActionItem> {
        let r = items::create(&self.store(), person_id, source_meeting_id, text);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn get_item(&self, id: i64) -> Result<ActionItem> {
        items::get(&self.store(), id)
    }

    pub fn list_open_items(&self) -> Result<Vec<ActionItem>> {
        items::list_open_all(&self.store())
    }

    pub fn list_open_items_for_person(&self, person_id: i64) -> Result<Vec<ActionItem>> {
        items::list_open_for_person(&self.store(), person_id)
    }

    pub fn list_done_items_for_person(&self, person_id: i64) -> Result<Vec<ActionItem>> {
        items::list_done_for_person(&self.store(), person_id)
    }

    pub fn open_item_count(&self, person_id: i64) -> Result<i64> {
        items::open_count_for_person(&self.store(), person_id)
    }

    pub fn complete_item(&self, id: i64) -> Result<ActionItem> {
        let r = items::complete(&self.store(), id);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn reopen_item(&self, id: i64) -> Result<ActionItem> {
        let r = items::reopen(&self.store(), id);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn carry_item(&self, id: i64) -> Result<ActionItem> {
        let r = items::carry(&self.store(), id);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn set_item_pinned(&self, id: i64, pinned: bool) -> Result<ActionItem> {
        let r = items::set_pinned(&self.store(), id, pinned);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn edit_item_text(&self, id: i64, text: &str) -> Result<ActionItem> {
        let r = items::edit_text(&self.store(), id, text);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    pub fn set_item_comment(&self, id: i64, comment: &str) -> Result<ActionItem> {
        let r = items::set_comment(&self.store(), id, comment);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    // Calendar ----------------------------------------------------------------

    /// Parse `ics_text` and upsert it under the feed identified by
    /// `(kind, source)`; `label` is updated on re-sync. Parsing happens
    /// *before* any database write so a bad feed cannot half-sync. The etag
    /// (when the caller tracks one) is stored for the next conditional fetch.
    pub fn sync_feed(
        &self,
        label: &str,
        kind: FeedSourceKind,
        source: &str,
        ics_text: &str,
        etag: Option<&str>,
    ) -> Result<(i64, ImportReport)> {
        let events = parse_ics(ics_text)?;
        let store = self.store();
        // The quota is checked before the feed row is touched: the documented
        // refusal is whole-sync, and a gate that ran after `upsert_feed`
        // would leave a new feed or a changed label behind on refusal.
        calendar::check_sync_quota(&store, kind, source, &events)?;
        let feed_id = calendar::upsert_feed(&store, label, kind, source)?;
        let report = calendar::upsert_events(&store, feed_id, &events)?;
        calendar::set_feed_etag(&store, feed_id, etag)?;
        if kind == FeedSourceKind::Url {
            // A sync of the feed succeeded: its destination was asked and
            // answered — the user approving it, by a manual fetch or by
            // pasting it in. A URL feed a restore installed paused is now
            // free to fetch on its own (see `settings::resume_feed_source`).
            settings::resume_feed_source(&store, source)?;
        }
        Ok((feed_id, report))
    }

    /// Sync fetched ICS into an *existing* feed, by id — the refresh path's
    /// door. The feed is read first and answered `NotFound` when it is gone:
    /// a feed deleted between the fetch and the sync (a restore landing
    /// mid-fetch, say) refuses the stale bytes instead of being recreated by
    /// an upsert — which is what [`sync_feed`](Self::sync_feed)'s
    /// by-source upsert would do, resurrecting a feed the user (or a
    /// restore) removed. Parsing still happens before any write. A successful
    /// sync lifts a URL feed's restore pause, as `sync_feed` does.
    pub fn sync_feed_into(
        &self,
        feed_id: i64,
        ics_text: &str,
        etag: Option<&str>,
    ) -> Result<ImportReport> {
        let events = parse_ics(ics_text)?;
        let store = self.store();
        let feed = calendar::get_feed(&store, feed_id)?;
        let report = calendar::upsert_events(&store, feed_id, &events)?;
        calendar::set_feed_etag(&store, feed_id, etag)?;
        if feed.source_kind == FeedSourceKind::Url {
            settings::resume_feed_source(&store, &feed.source)?;
        }
        Ok(report)
    }

    pub fn get_feed(&self, id: i64) -> Result<CalendarFeed> {
        calendar::get_feed(&self.store(), id)
    }

    pub fn list_feeds(&self) -> Result<Vec<CalendarFeed>> {
        calendar::list_feeds(&self.store())
    }

    /// Records that a feed's source was asked at `at`, whatever it answered:
    /// the fetcher calls this after a 200, a 304 *and* a failure, since
    /// "we looked, and learned nothing" is the fact automatic refresh needs in
    /// order to wait an interval instead of retrying an unreachable URL every
    /// tick. The clock stays the caller's, as it does for `due_report`'s
    /// `today`, so a test can put a check an hour in the past without waiting
    /// for one.
    pub fn mark_feed_checked(&self, id: i64, at: DateTime<Utc>) -> Result<()> {
        calendar::mark_feed_checked(&self.store(), id, at)
    }

    /// The feed sources a restore installed paused: URL feeds that arrived
    /// with a backup's contents, not with this machine's user. The app's
    /// fetch gate asks this before asking a URL on its own; a successful
    /// sync of the feed lifts its pause (see [`sync_feed`] and
    /// [`sync_feed_into`]). File feeds have no source to fetch and are
    /// never paused.
    pub fn paused_feed_sources(&self) -> Result<Vec<String>> {
        settings::paused_feed_sources(&self.store())
    }

    /// Minutes between the app's own checks of URL feeds, or `None` for "never" —
    /// the answer the user chose on the feeds screen, which is the only place it
    /// is written. A database nobody has chosen in answers
    /// [`DEFAULT_REFRESH_MINUTES`](settings::DEFAULT_REFRESH_MINUTES), so
    /// upgrading does not change when a feed gets asked.
    ///
    /// What the app *does* with the answer is the caller's: this stores the choice, and
    /// a running schedule follows a new one only once the screen has told it.
    /// Keeping the two apart is what lets the buttons and `⌘R` keep working while
    /// the answer is `None` — off means "not on a timer", never "not fetchable".
    pub fn feed_refresh_minutes(&self) -> Result<Option<i64>> {
        settings::refresh_minutes(&self.store())
    }

    /// Writes that choice; `None` is the "never" row rather than a deletion, so
    /// that only a database nobody has chosen in reads as unchosen. Refuses a
    /// number too small to be a schedule or too long to be a refresh.
    ///
    /// Deliberately not part of a JSON backup, and a restore leaves it alone: how
    /// often this machine asks a server is not content the file is a snapshot of,
    /// and a restore that reset it would turn a chosen "never" back into an hour
    /// without saying so.
    pub fn set_feed_refresh_minutes(&self, minutes: Option<i64>) -> Result<()> {
        let r = settings::set_refresh_minutes(&self.store(), minutes);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    /// The user's own email address — the recap's CC — or `None` when nobody
    /// has chosen one. The Settings window's General tab is the only place it
    /// is written, and like the interval it is deliberately outside the JSON
    /// backup: whose mailbox this machine sends from is not content the file
    /// is a snapshot of.
    pub fn user_email(&self) -> Result<Option<String>> {
        settings::user_email(&self.store())
    }

    /// Writes the address; blank-is-nothing, so clearing the field writes the
    /// chosen-blank row rather than deleting it — the interval's "never"
    /// discipline, one preference over.
    pub fn set_user_email(&self, email: Option<&str>) -> Result<()> {
        let r = settings::set_user_email(&self.store(), email);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    /// The chosen Obsidian folder's path — the folder the 1:1 markdown notes
    /// ride into — or `None` when nobody has chosen one, which is how the
    /// export stays off. The Settings window's General tab is the only place
    /// it is written, and like the other two it is deliberately outside the
    /// JSON backup: which folder on this machine holds the vault is not
    /// content the file is a snapshot of.
    pub fn obsidian_folder(&self) -> Result<Option<String>> {
        settings::obsidian_folder(&self.store())
    }

    /// Writes the folder choice; blank-is-nothing, so turning the export off
    /// writes the chosen-blank row rather than deleting it — the address's
    /// discipline, one preference over.
    pub fn set_obsidian_folder(&self, folder: Option<&str>) -> Result<()> {
        let r = settings::set_obsidian_folder(&self.store(), folder);
        if r.is_ok() { self.backup_after_write(); }
        r
    }

    /// The schema the 1:1 note fields are built from: the `schema.json`
    /// beside the database when there is one, the built-in default
    /// otherwise — plus the warning to show when a file exists but could
    /// not be used. Read fresh on every call, so a hand edit takes effect
    /// the next time a record form opens, no restart. An in-memory database
    /// has no directory and always answers the default.
    pub fn schema(&self) -> (Schema, Option<String>) {
        match self.path.as_deref() {
            // A bare relative name has no directory of its own; `.` is where
            // the store actually sits, so the file is still looked for beside
            // it.
            Some(path) => {
                let dir = path.parent().unwrap_or(Path::new("."));
                Schema::load(&dir.join("schema.json"))
            }
            None => (Schema::default_schema(), None),
        }
    }

    pub fn next_event_for_person(&self, person_id: i64) -> Result<Option<CalendarEvent>> {
        let store = self.store();
        let now = Utc::now();
        let row = calendar::next_event_for_person(&store, person_id, now)?;
        // The person's series can meet before any row does: the next 1:1 is
        // the sooner of the two, and an archived or cadence-less person has no
        // side of the comparison at all.
        let person = people::get(&store, person_id)?;
        if person.cadence == Cadence::None || person.is_archived {
            return Ok(row);
        }
        let today = now.with_timezone(&Local).date_naive();
        // The first occurrence on or after today, then the first whose instant
        // has not passed: a 09:00 series read at 08:00 is due today, not next
        // week.
        let Some(mut date) = occurrences::first_on_or_after(&person, today) else {
            return Ok(row);
        };
        let mut occ = occurrences::event_for(&person, date);
        if occ.start_at <= now {
            let Some(next) = occurrences::next_after(&person, date) else {
                return Ok(row);
            };
            date = next;
            occ = occurrences::event_for(&person, date);
        }
        match row {
            Some(row) if row.start_at <= occ.start_at => Ok(Some(row)),
            Some(_) => Ok(Some(occ)),
            None => Ok(Some(occ)),
        }
    }

    /// The next stored event row matched to `person_id` — a synced feed's or
    /// a hand-made local one. The person's own composed series never counts
    /// as a booking: the due queue's booked-beats-overdue display stands on
    /// this read, while `next_event_for_person` answers the sooner of the two.
    pub fn next_booked_event_for_person(&self, person_id: i64) -> Result<Option<CalendarEvent>> {
        let store = self.store();
        calendar::next_event_for_person(&store, person_id, Utc::now())
    }

    pub fn upcoming_events(&self, within_days: i64) -> Result<Vec<CalendarEvent>> {
        let now = Utc::now();
        self.composed_events(now, now + Duration::days(within_days))
    }

    /// Schedule a 1:1 by hand: stored under the built-in local feed, created
    /// on first use, with a generated `tom-<nanos>` uid that marks the row as
    /// machine-issued rather than feed-owned (no re-sync will ever claim it).
    /// Events always have a person, so the person is checked before anything
    /// is written — a refusal leaves no built-in feed row behind.
    pub fn create_event(
        &self,
        person_id: i64,
        summary: &str,
        start_at: DateTime<Utc>,
        end_at: Option<DateTime<Utc>>,
    ) -> Result<CalendarEvent> {
        let store = self.store();
        people::get(&store, person_id)?;
        let feed_id = calendar::get_or_create_local_feed(&store)?;
        let nanos = Utc::now().timestamp_nanos_opt().unwrap_or_default();
        calendar::create_event(&store, feed_id, format!("tom-{nanos}"), person_id, summary, start_at, end_at)
    }

    /// The whole half-open window `[start, end)` of effective times, soonest
    /// first — one read for a month view. An inverted or empty window is the
    /// refusal sentence rather than a silently empty month.
    pub fn events_between(&self, start: DateTime<Utc>, end: DateTime<Utc>) -> Result<Vec<CalendarEvent>> {
        if end <= start {
            return Err(TomError::Validation("start must be before end".into()));
        }
        self.composed_events(start, end)
    }

    /// The window's rows plus every active series' occurrences in it, one
    /// list, soonest first. Occurrences are generated per person over the
    /// window's *local* day range — the month grid's cells are local days —
    /// and the composed instants are filtered back into the half-open UTC
    /// window, which is what keeps an occurrence at the window's first instant
    /// in and one at its last out, whatever the offset says.
    fn composed_events(&self, start: DateTime<Utc>, end: DateTime<Utc>) -> Result<Vec<CalendarEvent>> {
        let store = self.store();
        let mut events = calendar::list_between(&store, start, end)?;
        let first_day = start.with_timezone(&Local).date_naive();
        let last_day = (end - Duration::microseconds(1)).with_timezone(&Local).date_naive();
        // One grouped read of the skips for the whole loop, not one rescan
        // per person.
        let skipped_all = skips::dates_by_person(&store)?;
        for p in people::list(&store, false)? {
            if p.cadence == Cadence::None {
                continue;
            }
            let skipped: &[NaiveDate] =
                skipped_all.get(&p.id).map(Vec::as_slice).unwrap_or_default();
            for d in occurrences::dates_in_window(&p, skipped, first_day, last_day) {
                let occ = occurrences::event_for(&p, d);
                if occ.start_at >= start && occ.start_at < end {
                    events.push(occ);
                }
            }
        }
        events.sort_by(|a, b| a.start_at.cmp(&b.start_at).then(a.id.cmp(&b.id)));
        Ok(events)
    }

    /// The series as a whole: one cadence, one start day, one hour. The
    /// person's cadence fields *are* the series, so this door writes them —
    /// and a `none` cadence takes the day and the hour with it, because a
    /// leftover anchor would schedule a meeting the person no longer has.
    pub fn set_person_series(
        &self,
        person_id: i64,
        cadence: Cadence,
        start_date: NaiveDate,
        series_time: String,
    ) -> Result<Person> {
        let time = people::clean_series_time(Some(series_time.as_str()))?;
        people::set_series(&self.store(), person_id, cadence, Some(start_date), time)
    }

    /// Cancel one occurrence: the day is marked, the generation leaves it out,
    /// and nothing stored is touched, because nothing is stored.
    pub fn skip_occurrence(&self, person_id: i64, date: NaiveDate) -> Result<()> {
        skips::skip(&self.store(), person_id, date)
    }

    /// Reschedule one occurrence: the old day is skipped and a single
    /// hand-scheduled 1:1 stands in its place on the new day, at the series'
    /// hour. One transaction, so a refusal or a crash never leaves a series
    /// that is both missing its old day and missing its new event.
    pub fn move_occurrence(
        &self,
        person_id: i64,
        from_date: NaiveDate,
        to_date: NaiveDate,
    ) -> Result<CalendarEvent> {
        let store = self.store();
        let p = people::get(&store, person_id)?;
        let skipped = skips::dates_for(&store, person_id)?;
        // The day must be the series' and unmarked: moving a day that was
        // never a meeting would skip nothing and invent an event out of air.
        if !occurrences::dates_in_window(&p, &skipped, from_date, from_date).contains(&from_date) {
            return Err(TomError::Validation(
                "That day is not part of this 1:1's schedule.".into(),
            ));
        }
        // The built-in feed is infrastructure, not the move itself: it is
        // harmless for it to exist even if the transaction below rolls back,
        // so it is resolved first, outside — the transaction then carries
        // only the two writes that *are* the move.
        let feed_id = calendar::get_or_create_local_feed(&store)?;
        // One transaction: the mark and the event stand or fall together, so
        // a refusal or a crash never leaves a series missing both its old day
        // and its new one. Every refusal happened above — inside the
        // transaction only writes that cannot be refused remain, and the
        // skip's own idempotency check is the window check above, the store's
        // lock held for the whole call.
        let start_at = occurrences::compose(to_date, p.series_time.as_deref());
        let nanos = Utc::now().timestamp_nanos_opt().unwrap_or_default();
        let uid = format!("tom-{nanos}");
        let summary = format!("1:1 with {}", p.name);
        let event_id = store.transaction(|tx| {
            skips::skip_in(tx, person_id, from_date)?;
            let id = repository::next_id_in(tx, crate::db::CALENDAR_EVENTS)?;
            let doc =
                calendar::manual_event_doc(id, feed_id, uid, person_id, &summary, start_at, None)?;
            tx.collection(crate::db::CALENDAR_EVENTS)?.insert(doc)?;
            Ok(id)
        })?;
        // The row comes back through the ordinary reader, so what the caller
        // reads is what every read will show.
        calendar::get_event(&store, event_id)
    }

    /// Cancel a hand-scheduled 1:1. A feed's row is refused — deleting it
    /// here would not delete it there, and the next fetch would bring it
    /// back, so the sentence points at the owning calendar. An occurrence is
    /// refused with its own doors: the day is skipped, the series is edited.
    pub fn delete_event(&self, id: i64) -> Result<()> {
        if id < 0 {
            return Err(TomError::Validation(
                "This 1:1 repeats — cancel the day from its chip instead.".into(),
            ));
        }
        let store = self.store();
        let source = calendar::event_feed_source(&store, id)?.ok_or(TomError::NotFound {
            entity: "calendar event",
            id,
        })?;
        if source != calendar::LOCAL_FEED_SOURCE {
            return Err(TomError::Validation(
                "That 1:1 comes from a synced feed — cancel it in that calendar.".into(),
            ));
        }
        calendar::delete_event(&store, id)
    }

    /// Retime or re-assign an event; each `None` leaves its field alone and
    /// times land in the override columns, so a feed re-sync never snaps back
    /// what a person corrected (`calendar::edit_event` carries the rules).
    pub fn edit_event(
        &self,
        id: i64,
        person_id: Option<i64>,
        start_at: Option<DateTime<Utc>>,
        end_at: Option<DateTime<Utc>>,
    ) -> Result<CalendarEvent> {
        // Negative ids are occurrences, not rows: editing one means editing
        // the series it came from, and the sentence says so.
        if id < 0 {
            return Err(TomError::Validation(
                "This 1:1 repeats — cancel the day or edit the series instead.".into(),
            ));
        }
        calendar::edit_event(&self.store(), id, person_id, start_at, end_at)
    }

    // Search ------------------------------------------------------------------

    /// Full-text search over people, meetings, and action items in one call;
    /// `limit` caps each section independently. A blank query is a
    /// `Validation` error; punctuation in the query is literal text, never
    /// search syntax, and words match as prefixes ("rev" finds "review").
    pub fn search(&self, query: &str, limit: i64) -> Result<SearchResults> {
        search::all(&self.store(), query, limit)
    }

    // Due report --------------------------------------------------------------

    /// People due (or overdue) for their next 1:1 as of `today`, soonest
    /// first. Persons with `Cadence::None` and archived persons are excluded.
    ///
    /// The series is fixed, so "due" is a settled-slot question rather than a
    /// rolling one: each occurrence is a slot, and a slot is settled when a
    /// meeting landed in it (the day it names up to the day before the next
    /// one). A person is due for the most recent unsettled slot that has
    /// arrived; a miss nags until the next slot replaces it, and a meeting
    /// late for a slot settles that slot — the forgiveness the rolling rule
    /// never had. Skipped days are not slots at all.
    pub fn due_report(&self, today: NaiveDate) -> Result<Vec<DueEntry>> {
        let store = self.store();
        // One read each of the skips and the meeting dates, grouped by person:
        // the per-person rescans this replaces were O(P×M) on the home
        // screen's every refresh.
        let skipped_all = skips::dates_by_person(&store)?;
        let met_all = meetings::occurred_dates_by_person(&store)?;
        let mut entries = Vec::new();
        for p in people::list(&store, false)? {
            if p.cadence == Cadence::None {
                continue;
            }
            let start = occurrences::start_of(&p);
            if start > today {
                continue;
            }
            let skipped: &[NaiveDate] =
                skipped_all.get(&p.id).map(Vec::as_slice).unwrap_or_default();
            let met: &[NaiveDate] = met_all.get(&p.id).map(Vec::as_slice).unwrap_or_default();
            // The arrived, unskipped slots, newest first; the first that no
            // meeting settled is the one the person is due for.
            let slots = occurrences::dates_in_window(&p, skipped, start, today);
            let mut due_on = None;
            for d in slots.iter().rev() {
                let Some(next) = occurrences::next_after(&p, *d) else {
                    // The series ends (a cadence that cannot step): the slot
                    // is settled by nothing, so it is the due one.
                    due_on = Some(*d);
                    break;
                };
                let settled = met.iter().any(|m| *m >= *d && *m < next);
                if !settled {
                    due_on = Some(*d);
                    break;
                }
            }
            if let Some(due_on) = due_on {
                entries.push(DueEntry {
                    person_id: p.id,
                    name: p.name,
                    last_met: met.iter().max().copied(),
                    due_on,
                });
            }
        }
        // Mirrors the NOCASE ordering the repository lists use.
        entries.sort_by(|a, b| {
            a.due_on
                .cmp(&b.due_on)
                .then(a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        Ok(entries)
    }

    // Backup ------------------------------------------------------------------

    /// The whole database as one pretty-printed JSON document — the
    /// local-first escape hatch: every row in plain text, readable by a
    /// later version or another tool. Timestamps and dates reuse the wire
    /// formats from `domain`, so the same parsers understand the file, and
    /// archived people are included (an export that quietly drops rows is
    /// worse than no export).
    pub fn export_json(&self) -> Result<String> {
        Self::export_json_from(&self.store())
    }

    /// The document itself, from an already-locked store — so
    /// [`restore_json`](Self::restore_json) can hold one lock across its
    /// snapshot and its apply, and the copy it writes is exactly the state
    /// the apply destroys.
    fn export_json_from(store: &Store) -> Result<String> {
        let people_rows: Vec<_> = people::list(&store, true)?
            .into_iter()
            .map(|p| {
                json!({
                    "id": p.id,
                    "name": p.name,
                    "email": p.email,
                    "team": p.team,
                    "cadence": p.cadence.as_str(),
                    "cadence_anchor": p.cadence_anchor.map(fmt_date),
                    "series_time": p.series_time,
                    "color_seed": p.color_seed,
                    "notes": p.notes,
                    "is_archived": p.is_archived,
                    "created_at": fmt_dt(p.created_at),
                    "updated_at": fmt_dt(p.updated_at),
                })
            })
            .collect();
        let meeting_rows: Vec<_> = meetings::list_all(&store)?
            .into_iter()
            .map(|m| {
                json!({
                    "id": m.id,
                    "person_id": m.person_id,
                    "occurred_at": fmt_dt(m.occurred_at),
                    "duration_min": m.duration_min,
                    "channel": m.channel,
                    "summary": m.summary,
                    // The frozen field snapshot travels whole — key, label,
                    // email flag and value per field — so a restore writes
                    // back exactly the fields the meeting was recorded with.
                    "fields": m.fields,
                    "created_at": fmt_dt(m.created_at),
                    "updated_at": fmt_dt(m.updated_at),
                })
            })
            .collect();
        let item_rows: Vec<_> = items::list_all(&store)?
            .into_iter()
            .map(|i| {
                json!({
                    "id": i.id,
                    "person_id": i.person_id,
                    "source_meeting_id": i.source_meeting_id,
                    "text": i.text,
                    "status": i.status.as_str(),
                    "comment": i.comment,
                    "carried_from_id": i.carried_from_id,
                    "carry_count": i.carry_count,
                    "pinned": i.pinned,
                    "done_at": i.done_at.map(fmt_dt),
                    "created_at": fmt_dt(i.created_at),
                    "updated_at": fmt_dt(i.updated_at),
                })
            })
            .collect();
        // `last_checked_at` is deliberately absent: when some machine last
        // knocked on a URL is that machine's business, not the data's. Leaving it
        // out also keeps a version-1 file reading identically in either
        // direction — `restore` sees no new field and leaves the column NULL, so
        // a restored database fetches its feeds again soon rather than trusting
        // a stamp from wherever the file came from.
        let feed_rows: Vec<_> = calendar::list_feeds(&store)?
            .into_iter()
            .map(|f| {
                json!({
                    "id": f.id,
                    "label": f.label,
                    "source_kind": f.source_kind.as_str(),
                    "source": f.source,
                    "etag": f.etag,
                    "last_sync_at": f.last_sync_at.map(fmt_dt),
                })
            })
            .collect();
        let event_rows: Vec<_> = calendar::list_events_all(&store)?
            .into_iter()
            .map(|e| {
                json!({
                    "id": e.id,
                    "feed_id": e.feed_id,
                    "uid": e.uid,
                    "person_id": e.person_id,
                    "summary": e.summary,
                    "attendees": e.attendees,
                    "start_at": fmt_dt(e.start_at),
                    "end_at": e.end_at.map(fmt_dt),
                })
            })
            .collect();
        // The days a person chose not to meet, one row per (person, day) — the
        // table's own shape, in its own order, so a restore writes back exactly
        // what was read.
        let skipped_rows: Vec<_> = skips::all(&store)?
            .into_iter()
            .map(|(person_id, d)| json!({ "person_id": person_id, "date": fmt_date(d) }))
            .collect();
        let doc = json!({
            // One number governs both directions: `restore` refuses any other.
            "version": BACKUP_VERSION,
            "exported_at": fmt_dt(Utc::now()),
            "people": people_rows,
            "meetings": meeting_rows,
            "action_items": item_rows,
            "calendar_feeds": feed_rows,
            "skipped_dates": skipped_rows,
            "calendar_events": event_rows,
        });
        Ok(serde_json::to_string_pretty(&doc)?)
    }

    /// The saved 1:1s as an Excel workbook: one sheet per person who has at
    /// least one meeting (alphabetical by the sanitized sheet name, archived
    /// included — the backup's "everything saved" rule), one row per 1:1,
    /// oldest first, in the local zone `timezone` names. The zone is the
    /// caller's, sent as an IANA identifier: the core stores UTC and has no
    /// local zone of its own, so "the user's time" cannot be known here. The
    /// bytes cross the bridge base64-encoded; the refusals are one-sentence
    /// user text — no meetings at all, a zone the core does not know, or a
    /// range the caller asked for that matched nothing.
    ///
    /// `from`/`to` are the optional local-day range: a meeting is in when the
    /// day the sheet prints for it — its stored instant rendered in
    /// `timezone` — falls inside `[from, to]`, both ends inclusive; a
    /// one-sided range is open at the missing end. The range refusals run
    /// before any data is read: a reversed or future range is refused
    /// whatever the database holds.
    pub fn export_meetings_xlsx(
        &self,
        timezone: &str,
        from: Option<NaiveDate>,
        to: Option<NaiveDate>,
    ) -> Result<Vec<u8>> {
        let tz: Tz = timezone
            .parse()
            .map_err(|_| TomError::Export(format!("Unknown timezone: {timezone}")))?;
        // The range refusals run before the data reads: a bad range is bad
        // whatever the database holds.
        if let (Some(f), Some(t)) = (from, to) {
            if f > t {
                return Err(TomError::Export("The start date is after the end date".into()));
            }
        }
        let today = Utc::now().with_timezone(&tz).date_naive();
        if from.is_some_and(|f| f > today) || to.is_some_and(|t| t > today) {
            return Err(TomError::Export("Dates cannot be in the future".into()));
        }
        let store = self.store();
        let people_rows = people::list(&store, true)?;
        let meeting_rows = meetings::list_all(&store)?;
        if meeting_rows.is_empty() {
            return Err(TomError::Export("No 1:1s to export yet".into()));
        }
        let range_given = from.is_some() || to.is_some();
        let meeting_rows: Vec<_> = if range_given {
            // Open at the missing end: an unbounded end is the whole table.
            let lo = from.unwrap_or(NaiveDate::MIN);
            let hi = to.unwrap_or(NaiveDate::MAX);
            meeting_rows
                .into_iter()
                .filter(|m| {
                    let day = m.occurred_at.with_timezone(&tz).date_naive();
                    day >= lo && day <= hi
                })
                .collect()
        } else {
            meeting_rows
        };
        if range_given && meeting_rows.is_empty() {
            return Err(TomError::Export("No 1:1s in the selected date range".into()));
        }
        // The columns are the union of the current schema and every key the
        // meetings' frozen snapshots carry — a field a document does not have
        // writes a blank cell. A schema warning does not stop the export: the
        // file is written from whatever schema is readable, default included.
        let (schema, _) = self.schema();
        xlsx::build_workbook(&people_rows, &meeting_rows, &tz, &schema)
    }

    /// What a JSON backup would write, without writing a byte: row counts per
    /// table, plus the stamp the export put on it. Everything a human or a
    /// different build could have left behind in the file — a version this build
    /// does not know, a row referring to a row that is not in the file, an enum
    /// spelled wrong — is reported here instead of halfway through a write. The
    /// message is written to be shown as it is.
    pub fn check_restore_json(&self, text: &str) -> Result<RestorePreview> {
        Ok(restore::parse(text)?.preview())
    }

    /// Row counts of the live database: the other half of the restore
    /// confirmation, since "this replaces every row" lands harder next to the
    /// numbers it would replace.
    pub fn current_counts(&self) -> Result<TableCounts> {
        repository::counts(&self.store())
    }

    /// Where this database keeps its automatic pre-restore snapshot: `Some` only
    /// when one is sitting there to read back. The app asks this to decide
    /// whether an "undo the last restore" is on offer at all, so the question is
    /// one `stat`, not a parse — the stamp inside the file is for the confirmation
    /// dialog, which reads the file anyway.
    pub fn restore_backup_path(&self) -> Option<String> {
        let slot = restore_slot(self.path.as_deref()?);
        slot.exists().then(|| slot.display().to_string())
    }

    /// Replaces the whole database with a JSON backup — people, meetings, items,
    /// feeds and events, ids and timestamps included, so a restore is a return to
    /// where the export was taken rather than a copy of it. The file is validated
    /// first and everything happens in one transaction, so a bad file cannot leave
    /// a half-restored database behind; see `restore` for why this replaces instead
    /// of merging, and `check_restore_json` for the size of the change before
    /// agreeing to it.
    ///
    /// What it is about to destroy is written out first ([`snapshot`]), so a
    /// restore is no longer the one operation in the app with no way back — and a
    /// snapshot that cannot be written stops the restore rather than letting it
    /// run unprotected.
    pub fn restore_json(&self, text: &str) -> Result<RestoreReport> {
        // Validated before the snapshot: a file that cannot restore should not
        // cost the user a rewritten slot (which would also throw away the record
        // of the last thing they really did replace).
        let backup = restore::parse(text)?;
        // One lock held across the snapshot and the apply: a write landing
        // between them — a feed sync, an edit — would be destroyed by the
        // restore without ever being copied, and the undo slot would hold a
        // database that never existed in this order. The lock is taken once,
        // here, so nothing nested can reach for it twice.
        let store = self.store();
        let backup_path = self.snapshot(&store)?;
        let counts = restore::apply(&store, &backup)?;
        Ok(RestoreReport { counts, backup_path })
    }

    /// Writes the current database to `RESTORE_SLOT` and returns its path (
    /// `None` for an in-memory database). Three details are the point:
    ///
    /// - It runs *before* [`restore::apply`], so there is no order in which a
    ///   restore happened with nothing saved: either the copy exists or the
    ///   restore did not run.
    /// - It goes to a `.tmp` name first and is renamed into place. A write that
    ///   dies half-way — disk full, killed process — would otherwise leave a
    ///   truncated file wearing the slot's name, which is worse than no slot: it
    ///   reads as a backup and restores as an error, *after* the real data is gone.
    ///   A rename within one directory is atomic, so the slot holds either the
    ///   old copy or the new one, never a mix.
    /// - It exports through [`export_json`], one document format for both the
    ///   manual export and this one. So the snapshot carries no `last_checked_at`
    ///   either, and undoing a restore lets the feeds fetch again by themselves.
    ///
    /// The store arrives locked by the caller ([`restore_json`]), so the copy
    /// and the apply that follows it see one state of the database.
    fn snapshot(&self, store: &Store) -> Result<Option<String>> {
        let Some(path) = self.path.as_deref() else {
            return Ok(None);
        };
        let dir = restore_dir(path);
        fs::create_dir_all(&dir).map_err(|e| {
            TomError::Io(format!(
                "could not create {} to keep a copy of your database ({e})",
                dir.display()
            ))
        })?;
        let text = Self::export_json_from(store)?;
        let tmp = dir.join(format!("{RESTORE_SLOT}.tmp"));
        let slot = dir.join(RESTORE_SLOT);
        fs::write(&tmp, &text).map_err(|e| {
            TomError::Io(format!(
                "could not write a copy of your database to {} ({e})",
                tmp.display()
            ))
        })?;
        fs::rename(&tmp, &slot).map_err(|e| {
            // The half-written temp file is not worth keeping; its presence or
            // absence changes nothing for the user either way.
            let _ = fs::remove_file(&tmp);
            TomError::Io(format!(
                "could not put the copy of your database at {} ({e})",
                slot.display()
            ))
        })?;
        Ok(Some(slot.display().to_string()))
    }
}

/// The folder holding `db`'s automatic snapshots — a sibling of the database,
/// not something inside it: a backup has to survive the thing it is a backup of,
/// and it has to be reachable without a file panel to name it.
fn restore_dir(db: &Path) -> PathBuf {
    // A bare relative name ("tom.db") has no directory of its own; `.` is where
    // that database actually sits, so the folder is still beside it.
    db.parent().unwrap_or(Path::new(".")).join("backups")
}

/// The pre-restore snapshot belonging to a database at `db`.
fn restore_slot(db: &Path) -> PathBuf {
    restore_dir(db).join(RESTORE_SLOT)
}

/// A non-archived person whose next 1:1 is due on or before the queried day.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DueEntry {
    pub person_id: i64,
    pub name: String,
    pub last_met: Option<NaiveDate>,
    pub due_on: NaiveDate,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::{Cadence, EventKind, MeetingField};
    use chrono::TimeZone;

    fn date(y: i32, m: u32, d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(y, m, d).unwrap()
    }

    fn draft(name: &str, cadence: Cadence) -> PersonDraft {
        PersonDraft {
            name: name.into(),
            email: None,
            team: None,
            cadence,
            cadence_anchor: None,
            series_time: None,
            notes: String::new(),
        }
    }

    /// The default schema's four fields with blank values — what a record
    /// form starts from when the schema file says nothing.
    fn default_fields() -> Vec<MeetingField> {
        vec![
            MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: String::new() },
            MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: String::new() },
            MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: String::new() },
            MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: String::new() },
        ]
    }

    /// The default four fields with a value written in Other Notes — the
    /// shape most tests that say something in a note actually mean.
    fn fields_with_other_notes(value: &str) -> Vec<MeetingField> {
        let mut fields = default_fields();
        fields[3].value = value.into();
        fields
    }

    /// A meeting draft shaped the way `draft` shapes a person: everything
    /// most tests never look at is blank, so each writes just the fields it
    /// asserts on and lets a `..` arm take the rest from here.
    fn meeting(person_id: i64, summary: &str) -> MeetingDraft {
        MeetingDraft {
            person_id,
            occurred_at: Utc::now(),
            duration_min: None,
            channel: None,
            summary: summary.into(),
            fields: default_fields(),
            new_action_items: vec![],
        }
    }

    /// The VCALENDAR envelope around whatever lines a test wants: the parser
    /// reads CRLF text inside a calendar, and every feed test otherwise
    /// spelled the same shell again with a different payload inside. The
    /// malformed-feed test is deliberately the caller that skips this helper
    /// — no envelope is exactly what makes that feed malformed.
    fn vcalendar(event_lines: &[&str]) -> String {
        let mut lines = vec!["BEGIN:VCALENDAR"];
        lines.extend_from_slice(event_lines);
        lines.push("END:VCALENDAR");
        lines.join("\r\n")
    }

    // --- Series fields and skips -------------------------------------------

    #[test]
    fn series_time_round_trips_and_validates() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2026, 7, 9));
        d.series_time = Some("09:00".into());
        let p = svc.create_person(&d).unwrap();
        assert_eq!(p.series_time.as_deref(), Some("09:00"));

        // The strict shape is what keeps the wire and the wall clock honest:
        // a one-digit hour is a refusal, not a repair.
        let mut bad = draft("Bob", Cadence::Weekly);
        bad.series_time = Some("9:00".into());
        assert!(matches!(svc.create_person(&bad), Err(TomError::Validation(_))));

        // A blanked time is nothing, like every other optional field.
        let mut blank = draft("Cal", Cadence::None);
        blank.series_time = Some("   ".into());
        assert_eq!(svc.create_person(&blank).unwrap().series_time, None);

        // The update path writes it through.
        let mut u = draft("Ada", Cadence::Weekly);
        u.series_time = Some("14:30".into());
        u.cadence_anchor = Some(date(2026, 7, 9));
        assert_eq!(
            svc.update_person(p.id, &u).unwrap().series_time.as_deref(),
            Some("14:30")
        );
    }

    #[test]
    fn set_series_none_clears_anchor_and_time() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2026, 7, 9));
        d.series_time = Some("09:00".into());
        let p = svc.create_person(&d).unwrap();

        let p = crate::repository::people::set_series(
            &svc.store(),
            p.id,
            Cadence::Biweekly,
            Some(date(2026, 7, 12)),
            Some("10:15".into()),
        )
        .unwrap();
        assert_eq!(p.cadence, Cadence::Biweekly);
        assert_eq!(p.cadence_anchor, Some(date(2026, 7, 12)));
        assert_eq!(p.series_time.as_deref(), Some("10:15"));

        // No cadence is no series: the day and the time go with it.
        let p = crate::repository::people::set_series(
            &svc.store(),
            p.id,
            Cadence::None,
            Some(date(2026, 7, 12)),
            Some("10:15".into()),
        )
        .unwrap();
        assert_eq!(p.cadence, Cadence::None);
        assert_eq!(p.cadence_anchor, None);
        assert_eq!(p.series_time, None);

        // Unknown person is a refusal that writes nothing.
        assert!(matches!(
            crate::repository::people::set_series(
                &svc.store(),
                4242,
                Cadence::Weekly,
                Some(date(2026, 7, 1)),
                Some("09:00".into())
            ),
            Err(TomError::NotFound { .. })
        ));
    }

    #[test]
    fn skips_are_idempotent_and_listable() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::Weekly)).unwrap();
        crate::repository::skips::skip(&svc.store(), p.id, date(2026, 7, 9)).unwrap();
        crate::repository::skips::skip(&svc.store(), p.id, date(2026, 7, 9)).unwrap();
        crate::repository::skips::skip(&svc.store(), p.id, date(2026, 7, 16)).unwrap();

        // Skipping the same day twice is the same decision made again: the
        // markers hold one row per day, oldest first.
        let dates = crate::repository::skips::dates_for(&svc.store(), p.id).unwrap();
        assert_eq!(dates, vec![date(2026, 7, 9), date(2026, 7, 16)]);
    }

    // --- Composed reads: occurrences and real events ------------------------

    #[test]
    fn events_between_includes_occurrences_with_recurring_kind() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2027, 6, 2));
        d.series_time = Some("12:00".into());
        let ada = svc.create_person(&d).unwrap();

        let start = Utc.with_ymd_and_hms(2027, 6, 1, 0, 0, 0).unwrap();
        let end = Utc.with_ymd_and_hms(2027, 7, 1, 0, 0, 0).unwrap();
        let events = svc.events_between(start, end).unwrap();

        let days: Vec<String> = events
            .iter()
            .map(|e| e.start_at.format("%Y-%m-%d").to_string())
            .collect();
        assert_eq!(
            days,
            vec!["2027-06-02", "2027-06-09", "2027-06-16", "2027-06-23", "2027-06-30"]
        );
        for e in &events {
            assert_eq!(e.kind, EventKind::Recurring, "{days:?}");
            assert_eq!(e.person_id, Some(ada.id));
            assert_eq!(e.feed_id, 0);
            assert!(e.uid.starts_with(&format!("rec-{}-", ada.id)), "{}", e.uid);
            assert_eq!(e.summary, "1:1 with Ada");
            assert_eq!(e.end_at, None);
        }
    }

    #[test]
    fn composed_reads_merge_occurrences_and_events() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2027, 6, 2));
        d.series_time = Some("12:00".into());
        let ada = svc.create_person(&d).unwrap();

        // A hand-scheduled 1:1 on the 9th, half an hour after the occurrence's
        // own instant (composed locally — a fixed UTC time would sit on the
        // other side of it in half the world's time zones): both draw, in
        // effective-time order, one never hiding the other.
        let occ_at = crate::service::occurrences::compose(date(2027, 6, 9), Some("12:00"));
        svc.create_event(
            ada.id,
            "extra",
            occ_at + chrono::Duration::minutes(30),
            None,
        )
        .unwrap();

        let start = Utc.with_ymd_and_hms(2027, 6, 9, 0, 0, 0).unwrap();
        let end = Utc.with_ymd_and_hms(2027, 6, 10, 0, 0, 0).unwrap();
        let events = svc.events_between(start, end).unwrap();
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].kind, EventKind::Recurring);
        assert_eq!(events[1].kind, EventKind::Local);
    }

    #[test]
    fn a_malformed_stored_series_time_composes_at_the_default_without_panicking() {
        use chrono::Timelike;
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2027, 6, 2));
        d.series_time = Some("12:00".into());
        let ada = svc.create_person(&d).unwrap();

        // Hand-edit the store past the writers' validation: the composed read
        // must treat the malformed hour as absent, not panic.
        let mut update = nitrite::collection::Document::new();
        update.put("series_time", "9:00").unwrap();
        svc.store()
            .collection(crate::db::PEOPLE)
            .unwrap()
            .update(nitrite::filter::field("id").eq(ada.id), &update)
            .unwrap();

        let start = Utc.with_ymd_and_hms(2027, 6, 1, 0, 0, 0).unwrap();
        let end = Utc.with_ymd_and_hms(2027, 7, 1, 0, 0, 0).unwrap();
        let events = svc.events_between(start, end).unwrap();
        assert!(!events.is_empty());
        for e in &events {
            let local = e.start_at.with_timezone(&Local);
            assert_eq!(local.hour(), 9, "{}", e.start_at);
        }
    }

    #[test]
    fn upcoming_and_next_event_see_occurrences() {
        let svc = Service::open_in_memory().unwrap();
        let now = Utc::now();
        let today = now.with_timezone(&Local).date_naive();
        let mut d = draft("Ada", Cadence::Weekly);
        // Anchor two days out: the first occurrence is ahead of now, so it is
        // the person's next meeting whether a row exists or not.
        d.cadence_anchor = Some(today + Duration::days(2));
        let ada = svc.create_person(&d).unwrap();

        let next = svc.next_event_for_person(ada.id).unwrap().unwrap();
        assert_eq!(next.kind, EventKind::Recurring);
        assert_eq!(
            next.start_at.with_timezone(&Local).date_naive(),
            today + Duration::days(2)
        );
        assert!(
            svc.upcoming_events(7)
                .unwrap()
                .iter()
                .any(|e| e.kind == EventKind::Recurring),
            "upcoming_events carries the occurrence"
        );
    }

    #[test]
    fn real_events_carry_their_kind() {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        let local = svc
            .create_event(ada.id, "hand", Utc.with_ymd_and_hms(2027, 6, 1, 9, 0, 0).unwrap(), None)
            .unwrap();
        assert_eq!(local.kind, EventKind::Local);

        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:kind@feed",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "ATTENDEE:mailto:ada@example.com",
            "END:VEVENT",
        ]);
        svc.sync_feed("Work", FeedSourceKind::Url, "https://kind/feed.ics", &ics, None)
            .unwrap();
        let feed_event = svc
            .events_between(
                Utc.with_ymd_and_hms(2027, 6, 1, 0, 0, 0).unwrap(),
                Utc.with_ymd_and_hms(2027, 6, 2, 0, 0, 0).unwrap(),
            )
            .unwrap()
            .into_iter()
            .find(|e| e.uid == "kind@feed")
            .unwrap();
        assert_eq!(feed_event.kind, EventKind::Feed);
    }

    #[test]
    fn edit_event_refuses_a_synthetic_id() {
        let svc = Service::open_in_memory().unwrap();
        let synthetic = crate::service::occurrences::event_id(1, date(2027, 6, 9));
        let err = svc.edit_event(synthetic, None, None, None).unwrap_err();
        assert!(matches!(err, TomError::Validation(_)), "{err:?}");
        assert!(err.to_string().contains("repeats"), "{err}");
    }

    // --- The series' doors ---------------------------------------------------

    #[test]
    fn set_person_series_writes_all_three_fields() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::Weekly)).unwrap();

        let p = svc
            .set_person_series(p.id, Cadence::Biweekly, date(2026, 7, 12), "14:15".into())
            .unwrap();
        assert_eq!(p.cadence, Cadence::Biweekly);
        assert_eq!(p.cadence_anchor, Some(date(2026, 7, 12)));
        assert_eq!(p.series_time.as_deref(), Some("14:15"));

        // No cadence is no series: the day and the time go with it.
        let p = svc
            .set_person_series(p.id, Cadence::None, date(2026, 7, 12), "14:15".into())
            .unwrap();
        assert_eq!(p.cadence, Cadence::None);
        assert_eq!(p.cadence_anchor, None);
        assert_eq!(p.series_time, None);

        // A malformed time is a refusal that writes nothing.
        let before = svc.get_person(p.id).unwrap();
        assert!(matches!(
            svc.set_person_series(p.id, Cadence::Weekly, date(2026, 7, 1), "25:00".into()),
            Err(TomError::Validation(_))
        ));
        assert_eq!(svc.get_person(p.id).unwrap(), before);
    }

    #[test]
    fn skip_occurrence_needs_a_person_and_is_idempotent() {
        let svc = Service::open_in_memory().unwrap();
        assert!(matches!(
            svc.skip_occurrence(4242, date(2026, 7, 9)),
            Err(TomError::NotFound { .. })
        ));
        let p = svc.create_person(&draft("Ada", Cadence::Weekly)).unwrap();
        svc.skip_occurrence(p.id, date(2026, 7, 9)).unwrap();
        svc.skip_occurrence(p.id, date(2026, 7, 9)).unwrap();
        let skipped = crate::repository::skips::dates_for(&svc.store(), p.id).unwrap();
        assert_eq!(skipped, vec![date(2026, 7, 9)]);
    }

    #[test]
    fn move_occurrence_skips_and_creates_one_event() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2026, 7, 9));
        d.series_time = Some("09:00".into());
        let ada = svc.create_person(&d).unwrap();

        let moved = svc
            .move_occurrence(ada.id, date(2026, 7, 9), date(2026, 7, 11))
            .unwrap();
        assert_eq!(moved.kind, EventKind::Local);
        assert_eq!(moved.summary, "1:1 with Ada");

        // The 9th is skipped, the 11th is a real row, and the 16th keeps coming.
        let events = svc
            .events_between(
                Utc.with_ymd_and_hms(2026, 7, 8, 0, 0, 0).unwrap(),
                Utc.with_ymd_and_hms(2026, 7, 17, 0, 0, 0).unwrap(),
            )
            .unwrap();
        let kinds: Vec<_> = events.iter().map(|e| e.kind).collect();
        assert_eq!(kinds, vec![EventKind::Local, EventKind::Recurring]);
        assert_eq!(
            events[0].start_at.with_timezone(&Local).date_naive(),
            date(2026, 7, 11)
        );
        assert_eq!(
            events[1].start_at.with_timezone(&Local).date_naive(),
            date(2026, 7, 16)
        );
    }

    #[test]
    fn move_occurrence_refuses_a_non_occurrence_day() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2026, 7, 9));
        let ada = svc.create_person(&d).unwrap();

        // The 10th is not part of a weekly series that starts on the 9th.
        let err = svc
            .move_occurrence(ada.id, date(2026, 7, 10), date(2026, 7, 11))
            .unwrap_err();
        assert!(matches!(err, TomError::Validation(_)), "{err:?}");
        // Nothing was written: no skip, no event.
        assert!(crate::repository::skips::dates_for(&svc.store(), ada.id).unwrap().is_empty());
        assert!(svc
            .events_between(
                Utc.with_ymd_and_hms(2026, 7, 1, 0, 0, 0).unwrap(),
                Utc.with_ymd_and_hms(2026, 7, 31, 0, 0, 0).unwrap(),
            )
            .unwrap()
            .iter()
            .all(|e| e.kind == EventKind::Recurring));
    }

    #[test]
    fn delete_event_by_kind() {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        let local = svc
            .create_event(ada.id, "hand", Utc.with_ymd_and_hms(2027, 6, 1, 9, 0, 0).unwrap(), None)
            .unwrap();
        svc.delete_event(local.id).unwrap();
        assert!(matches!(
            svc.edit_event(local.id, None, None, None),
            Err(TomError::NotFound { .. })
        ));

        // A feed's row is not cancelable here: the owning calendar is.
        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:del@feed",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "ATTENDEE:mailto:ada@example.com",
            "END:VEVENT",
        ]);
        svc.sync_feed("Work", FeedSourceKind::Url, "https://del/feed.ics", &ics, None).unwrap();
        let feed_event = svc
            .events_between(
                Utc.with_ymd_and_hms(2027, 6, 1, 0, 0, 0).unwrap(),
                Utc.with_ymd_and_hms(2027, 6, 2, 0, 0, 0).unwrap(),
            )
            .unwrap()
            .into_iter()
            .find(|e| e.uid == "del@feed")
            .unwrap();
        let err = svc.delete_event(feed_event.id).unwrap_err();
        assert!(matches!(err, TomError::Validation(_)), "{err:?}");
        assert!(err.to_string().contains("synced feed"), "{err}");

        // An occurrence is not a row: the sentence points at its real doors.
        let synthetic = crate::service::occurrences::event_id(1, date(2027, 6, 9));
        let err = svc.delete_event(synthetic).unwrap_err();
        assert!(matches!(err, TomError::Validation(_)), "{err:?}");
        assert!(err.to_string().contains("repeats"), "{err}");
    }

    // --- The due queue: settled slots ---------------------------------------

    fn weekly_person(svc: &Service, anchor: NaiveDate) -> Person {
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(anchor);
        svc.create_person(&d).unwrap()
    }

    fn meet(svc: &Service, person_id: i64, on: NaiveDate) {
        svc.create_meeting(&MeetingDraft {
            occurred_at: on.and_hms_opt(10, 0, 0).unwrap().and_utc(),
            duration_min: Some(30),
            ..meeting(person_id, "check-in")
        })
        .unwrap();
    }

    #[test]
    fn met_on_the_day_settles_the_slot() {
        let svc = Service::open_in_memory().unwrap();
        let p = weekly_person(&svc, date(2026, 7, 9));
        meet(&svc, p.id, date(2026, 7, 9));

        // The 9th is settled, the 16th has not arrived: nothing is due.
        assert!(svc.due_report(date(2026, 7, 9)).unwrap().is_empty());
        assert!(svc.due_report(date(2026, 7, 15)).unwrap().is_empty());
        // The 16th arrives: it is the due slot, exactly.
        let report = svc.due_report(date(2026, 7, 16)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].due_on, date(2026, 7, 16));
    }

    #[test]
    fn met_late_forgives_the_slot_it_covers() {
        let svc = Service::open_in_memory().unwrap();
        let p = weekly_person(&svc, date(2026, 7, 9));
        // Met on the 12th — late for the 9th's slot, which covers
        // [9th, 16th): the miss is forgiven, the 16th is next.
        meet(&svc, p.id, date(2026, 7, 12));

        assert!(svc.due_report(date(2026, 7, 15)).unwrap().is_empty());
        let report = svc.due_report(date(2026, 7, 16)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].due_on, date(2026, 7, 16));
        assert_eq!(report[0].last_met, Some(date(2026, 7, 12)));
    }

    #[test]
    fn a_miss_nags_until_the_next_slot() {
        let svc = Service::open_in_memory().unwrap();
        let p = weekly_person(&svc, date(2026, 7, 9));

        // Missed the 9th: nag on the 10th, still on the 15th — one entry,
        // the slot that was missed.
        for today in [date(2026, 7, 10), date(2026, 7, 15)] {
            let report = svc.due_report(today).unwrap();
            assert_eq!(report.len(), 1);
            assert_eq!(report[0].person_id, p.id);
            assert_eq!(report[0].due_on, date(2026, 7, 9));
        }
        // The 16th is a new slot: the old one is history, forgotten.
        let report = svc.due_report(date(2026, 7, 16)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].due_on, date(2026, 7, 16));
    }

    #[test]
    fn skipped_days_are_never_due() {
        let svc = Service::open_in_memory().unwrap();
        let p = weekly_person(&svc, date(2026, 7, 9));
        svc.skip_occurrence(p.id, date(2026, 7, 9)).unwrap();

        // The 9th was cancelled: on the 10th nothing is due, and the 16th is
        // the next slot, not yet due.
        assert!(svc.due_report(date(2026, 7, 10)).unwrap().is_empty());
        assert!(svc.due_report(date(2026, 7, 15)).unwrap().is_empty());
        let report = svc.due_report(date(2026, 7, 16)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].due_on, date(2026, 7, 16));
    }

    #[test]
    fn monthly_clamp_path_due() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Monthly);
        d.cadence_anchor = Some(date(2026, 1, 31));
        let p = svc.create_person(&d).unwrap();

        // Missed the 31st: the nag runs until the clamped 28th.
        let report = svc.due_report(date(2026, 2, 10)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].person_id, p.id);
        assert_eq!(report[0].due_on, date(2026, 1, 31));
        // On the 28th the clamped slot is due, exactly.
        let report = svc.due_report(date(2026, 2, 28)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].due_on, date(2026, 2, 28));
    }

    #[test]
    fn a_future_series_is_not_due_before_its_first_slot() {
        let svc = Service::open_in_memory().unwrap();
        let today = Utc::now().date_naive();
        let p = weekly_person(&svc, today + Duration::days(7));
        assert!(svc.due_report(today).unwrap().is_empty());
        assert!(svc.due_report(today + Duration::days(6)).unwrap().is_empty());
        let report = svc.due_report(today + Duration::days(7)).unwrap();
        assert_eq!(report.len(), 1);
        assert_eq!(report[0].person_id, p.id);
        assert_eq!(report[0].due_on, today + Duration::days(7));
    }

    #[test]
    fn archived_and_none_cadence_people_are_excluded() {
        let svc = Service::open_in_memory().unwrap();
        let archived = svc.create_person(&draft("Old", Cadence::Weekly)).unwrap();
        svc.set_person_archived(archived.id, true).unwrap();
        svc.create_person(&draft("Casual", Cadence::None)).unwrap();
        let today = Utc::now().date_naive();
        assert!(svc.due_report(today + Duration::days(30)).unwrap().is_empty());
    }

    #[test]
    fn sync_feed_matches_attendees_and_resyncs() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::None);
        d.email = Some(" Ada@Example.com ".into()); // validated, trimmed, kept
        let ada = svc.create_person(&d).unwrap();

        let feed = |summary: &str| {
            vcalendar(&[
                "BEGIN:VEVENT",
                "UID:e1@feed",
                &format!("SUMMARY:{summary}"),
                "DTSTART:20270601T140000Z",
                "ATTENDEE:mailto:ada@example.com",
                "END:VEVENT",
            ])
        };

        let (feed_id, report) = svc
            .sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &feed("1:1 Ada"), Some("etag-1"))
            .unwrap();
        assert_eq!(report.inserted, 1);
        assert_eq!(report.updated, 0);

        let f = svc.get_feed(feed_id).unwrap();
        assert_eq!(f.etag.as_deref(), Some("etag-1"));
        assert!(f.last_sync_at.is_some());

        // Attendee email matched the (trimmed, case-insensitively stored) person email.
        let next = svc.next_event_for_person(ada.id).unwrap();
        assert!(next.is_some());
        let next = next.unwrap();
        assert_eq!(next.summary, "1:1 Ada");
        assert_eq!(next.person_id, Some(ada.id));

        // Re-sync the same uid: counts as an update, and label follows the caller.
        let (_, report2) = svc
            .sync_feed("Work Calendar", FeedSourceKind::Url, "https://x/feed.ics", &feed("1:1 Ada — moved"), Some("etag-2"))
            .unwrap();
        assert_eq!((report2.inserted, report2.updated), (0, 1));
        assert_eq!(svc.get_feed(feed_id).unwrap().label, "Work Calendar");
        assert_eq!(
            svc.next_event_for_person(ada.id).unwrap().unwrap().summary,
            "1:1 Ada — moved"
        );
    }

    #[test]
    fn create_event_lands_on_the_local_feed_once() {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();

        let ev = svc
            .create_event(ada.id, "1:1 with Ada", Utc::now() + Duration::days(3), None)
            .unwrap();
        assert_eq!(ev.person_id, Some(ada.id));
        assert_eq!(ev.summary, "1:1 with Ada");
        assert!(ev.uid.starts_with("tom-"));

        // A second manual event joins the *same* built-in feed row — no
        // duplicate (source_kind, source) pair.
        let again = svc
            .create_event(ada.id, "1:1 with Ada", Utc::now() + Duration::days(10), None)
            .unwrap();
        assert_eq!(again.feed_id, ev.feed_id);

        // A second manual event joins the *same* built-in feed row — no
        // duplicate: exactly one local feed exists, whatever the manual
        // events.
        let local = svc
            .list_feeds()
            .unwrap()
            .iter()
            .filter(|f| f.source == calendar::LOCAL_FEED_SOURCE)
            .count();
        assert_eq!(local, 1);
        assert_eq!(svc.get_feed(ev.feed_id).unwrap().label, "TOM");

        // And the events are real rows for the ordinary reads.
        assert_eq!(svc.upcoming_events(14).unwrap().len(), 2);
        assert_eq!(svc.next_event_for_person(ada.id).unwrap().unwrap().id, ev.id);
    }

    #[test]
    fn create_event_requires_an_existing_person() {
        let svc = Service::open_in_memory().unwrap();
        let missing = svc.create_event(999, "1:1", Utc::now() + Duration::days(1), None);
        assert!(matches!(missing, Err(crate::TomError::NotFound { .. })));
        // Events always have a person, and a refusal writes nothing — not even
        // the built-in feed row.
        assert!(svc.list_feeds().unwrap().is_empty());
    }

    #[test]
    fn reads_report_the_override_time_and_filter_on_it() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::None);
        d.email = Some("ada@example.com".into());
        let ada = svc.create_person(&d).unwrap();
        svc.sync_feed(
            "Work",
            FeedSourceKind::Url,
            "https://x/feed.ics",
            &vcalendar(&[
                "BEGIN:VEVENT",
                "UID:e1@feed",
                "SUMMARY:1:1 Ada",
                "DTSTART:20270601T140000Z",
                "ATTENDEE:mailto:ada@example.com",
                "END:VEVENT",
            ]),
            None,
        )
        .unwrap();

        // No override yet: the feed's own value, byte for byte.
        let base = chrono::DateTime::parse_from_rfc3339("2027-06-01T14:00:00+00:00")
            .unwrap()
            .with_timezone(&Utc);
        let upcoming = svc.upcoming_events(400).unwrap();
        assert_eq!(upcoming[0].start_at, base);
        assert_eq!(upcoming[0].end_at, None);

        // An override (written through `edit_event`, the door the app itself
        // uses) replaces the reported times at every read…
        let moved = chrono::DateTime::parse_from_rfc3339("2027-05-20T09:00:00+00:00")
            .unwrap()
            .with_timezone(&Utc);
        let moved_end = chrono::DateTime::parse_from_rfc3339("2027-05-20T09:30:00+00:00")
            .unwrap()
            .with_timezone(&Utc);
        let event_id = svc.upcoming_events(400).unwrap()[0].id;
        svc.edit_event(event_id, None, Some(moved), Some(moved_end)).unwrap();
        let upcoming = svc.upcoming_events(400).unwrap();
        assert_eq!((upcoming[0].start_at, upcoming[0].end_at), (moved, Some(moved_end)));
        let next = svc.next_event_for_person(ada.id).unwrap().unwrap();
        assert_eq!((next.start_at, next.end_at), (moved, Some(moved_end)));

        // …and the window filter speaks the effective time too: an event whose
        // override puts it in the past is out of the upcoming window even
        // though the feed's own value is still inside it.
        let past = chrono::DateTime::parse_from_rfc3339("2025-01-01T09:00:00+00:00")
            .unwrap()
            .with_timezone(&Utc);
        svc.edit_event(event_id, None, Some(past), None).unwrap();
        assert!(svc.upcoming_events(400).unwrap().is_empty());
        assert!(svc.next_event_for_person(ada.id).unwrap().is_none());
    }

    /// The pieces every `events_between` test needs: a person and a local
    /// midnight-in-UTC instant builder (the grid's window edges are exactly
    /// that shape, whatever timezone the machine lives in).
    fn window_fixture() -> (Service, crate::domain::Person) {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        (svc, ada)
    }

    fn at(y: i32, m: u32, d: u32, h: u32) -> DateTime<Utc> {
        date(y, m, d).and_hms_opt(h, 0, 0).unwrap().and_utc()
    }

    #[test]
    fn events_between_is_half_open_and_ordered_by_effective_time() {
        // Review Focus 5: the grid hands over `[rangeStart, rangeEnd)` — an
        // event exactly at the first cell's midnight shows; one exactly at the
        // midnight after the last cell does not. Order is by effective time,
        // so this pins both edges and the sort in one window.
        let (svc, ada) = window_fixture();
        svc.create_event(ada.id, "second week", at(2027, 6, 5, 12), None).unwrap();
        svc.create_event(ada.id, "first edge", at(2027, 6, 1, 0), None).unwrap();
        svc.create_event(ada.id, "trailing edge", at(2027, 6, 8, 0), None).unwrap();

        let week = svc.events_between(at(2027, 6, 1, 0), at(2027, 6, 8, 0)).unwrap();
        let summaries: Vec<&str> = week.iter().map(|e| e.summary.as_str()).collect();
        assert_eq!(summaries, ["first edge", "second week"]);
    }

    #[test]
    fn events_between_covers_leap_day() {
        // A Feb-2028 month view is a full grid of days; the window must not
        // lose the 29th, nor leak it into March.
        let (svc, ada) = window_fixture();
        svc.create_event(ada.id, "leap 1:1", at(2028, 2, 29, 12), None).unwrap();
        assert_eq!(svc.events_between(at(2028, 2, 1, 0), at(2028, 3, 1, 0)).unwrap().len(), 1);
        assert!(svc.events_between(at(2028, 3, 1, 0), at(2028, 4, 1, 0)).unwrap().is_empty());
    }

    #[test]
    fn events_between_refuses_an_inverted_or_empty_window() {
        // A back-of-envelope month is a refusal sentence for the user, not a
        // panic and not an empty list pretending the month has no events.
        let (svc, _ada) = window_fixture();
        for (start, end) in [(at(2027, 6, 8, 0), at(2027, 6, 1, 0)), (at(2027, 6, 1, 0), at(2027, 6, 1, 0))] {
            let err = svc.events_between(start, end).unwrap_err();
            assert!(err.to_string().contains("start must be before end"), "{err}");
        }
    }

    #[test]
    fn an_edited_time_survives_the_next_resync() {
        // Review Focus 3: the user retimes a synced event; the next fetch of
        // the feed that owns it must not snap it back. The edited time wins at
        // every read; the feed's own value stays in the base column.
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::None);
        d.email = Some("ada@example.com".into());
        let ada = svc.create_person(&d).unwrap();
        let feed = || {
            vcalendar(&[
                "BEGIN:VEVENT",
                "UID:e1@feed",
                "SUMMARY:1:1 Ada",
                "DTSTART:20270601T140000Z",
                "ATTENDEE:mailto:ada@example.com",
                "END:VEVENT",
            ])
        };
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &feed(), None).unwrap();
        let ev = svc.next_event_for_person(ada.id).unwrap().unwrap();

        let moved = at(2027, 6, 3, 9);
        let moved_end = at(2027, 6, 3, 9) + Duration::minutes(30);
        let edited = svc.edit_event(ev.id, None, Some(moved), Some(moved_end)).unwrap();
        assert_eq!((edited.start_at, edited.end_at), (moved, Some(moved_end)));
        // edit_event(None) for the person never un-assigns an attendee-matched event.
        assert_eq!(edited.person_id, Some(ada.id));

        // The feed speaks again — the same ICS, so the upsert rewrites the
        // base columns; the override is what every read keeps reporting.
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &feed(), None).unwrap();
        let after = svc.next_event_for_person(ada.id).unwrap().unwrap();
        assert_eq!((after.start_at, after.end_at), (moved, Some(moved_end)));
        // The base column still holds what the feed said — the override is a
        // separate key, not a rewrite of the feed's value, so the raw document
        // is the only honest place to look.
        let doc = crate::repository::find_by_id(&svc.store(), crate::db::CALENDAR_EVENTS, ev.id)
            .unwrap()
            .unwrap();
        let base: String = doc.get("start_at").unwrap().as_string().unwrap().to_string();
        assert_eq!(base, crate::domain::fmt_dt(at(2027, 6, 1, 14)));
    }

    #[test]
    fn an_assigned_person_survives_the_next_resync() {
        // Review Focus 4 carried to its full shape: a manual assignment is a
        // person's correction exactly like a retimed hour, so it must live
        // where the next fetch of the owning feed cannot reach it. Re-syncing
        // the same ICS keeps the assignment at every read, while the feed's
        // own match — nobody, here — stands untouched in the base column.
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::None);
        d.email = Some("ada@example.com".into());
        let ada = svc.create_person(&d).unwrap();
        let feed = || {
            vcalendar(&[
                "BEGIN:VEVENT",
                "UID:e1@feed",
                "SUMMARY:Studio class",
                "DTSTART:20270601T140000Z",
                "ATTENDEE:mailto:nobody@example.com",
                "END:VEVENT",
            ])
        };
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &feed(), None).unwrap();
        let ev = svc.upcoming_events(400).unwrap().pop().unwrap();
        assert_eq!(ev.person_id, None);

        let assigned = svc.edit_event(ev.id, Some(ada.id), None, None).unwrap();
        assert_eq!(assigned.person_id, Some(ada.id));

        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &feed(), None).unwrap();
        let after = svc.upcoming_events(400).unwrap().pop().unwrap();
        assert_eq!(after.person_id, Some(ada.id));
        // The person's own door reads through the assignment too: the next
        // 1:1 for Ada is this event even after the feed spoke again.
        assert_eq!(svc.next_event_for_person(ada.id).unwrap().map(|e| e.id), Some(ev.id));
        // The feed's own match stands where the feed put it: still nobody —
        // read from the raw document, where the assignment cannot hide.
        let doc = crate::repository::find_by_id(&svc.store(), crate::db::CALENDAR_EVENTS, ev.id)
            .unwrap()
            .unwrap();
        let base_person = crate::repository::get_opt_i64(&doc, "person_id").unwrap();
        assert_eq!(base_person, None);
    }

    #[test]
    fn edit_event_assigns_an_unassigned_person_and_never_unassigns() {
        // Review Focus 4: an event whose attendee matched nobody still has a
        // door to a person — and no door out of one.
        let (svc, ada) = window_fixture();
        svc.sync_feed(
            "Work",
            FeedSourceKind::Url,
            "https://x/feed.ics",
            &vcalendar(&[
                "BEGIN:VEVENT",
                "UID:e1@feed",
                "SUMMARY:Team offsite",
                "DTSTART:20270601T140000Z",
                "ATTENDEE:mailto:nobody@example.com",
                "END:VEVENT",
            ]),
            None,
        )
        .unwrap();
        let ev = svc.upcoming_events(400).unwrap().pop().unwrap();
        assert_eq!(ev.person_id, None);

        let assigned = svc.edit_event(ev.id, Some(ada.id), None, None).unwrap();
        assert_eq!(assigned.person_id, Some(ada.id));
        // Times untouched by None: still the feed's value…
        assert_eq!(assigned.start_at, at(2027, 6, 1, 14));
        // …and a later None-person edit keeps the assignment.
        let retimed = svc.edit_event(ev.id, None, Some(at(2027, 6, 2, 10)), None).unwrap();
        assert_eq!(retimed.person_id, Some(ada.id));
        assert_eq!(retimed.start_at, at(2027, 6, 2, 10));

        // An unknown person is a refusal that writes nothing, and so is an
        // unknown event.
        let bad = svc.edit_event(ev.id, Some(999), None, None);
        assert!(matches!(bad, Err(crate::TomError::NotFound { .. })));
        assert_eq!(svc.upcoming_events(400).unwrap()[0].person_id, Some(ada.id));
        let gone = svc.edit_event(4242, None, Some(at(2027, 6, 3, 9)), None);
        assert!(matches!(gone, Err(crate::TomError::NotFound { .. })));
    }

    #[test]
    fn sync_feed_rejects_bad_ics_without_writing() {
        let svc = Service::open_in_memory().unwrap();
        let bad = ["BEGIN:VEVENT", "SUMMARY:no uid or start", "END:VEVENT"].join("\r\n");
        let err = svc.sync_feed("X", FeedSourceKind::File, "bad.ics", &bad, None);
        assert!(matches!(err, Err(crate::TomError::Calendar(_))));
        // No feed row was created for the failed feed.
        let missing = svc.get_feed(1);
        assert!(matches!(missing, Err(crate::TomError::NotFound { .. })));
    }

    #[test]
    fn feeds_are_listable_after_sync() {
        let svc = Service::open_in_memory().unwrap();
        assert!(svc.list_feeds().unwrap().is_empty());

        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:e1@feed",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "END:VEVENT",
        ]);
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, None)
            .unwrap();
        svc.sync_feed("Home", FeedSourceKind::File, "home.ics", &ics, None).unwrap();

        let feeds = svc.list_feeds().unwrap();
        assert_eq!(
            feeds.iter().map(|f| f.label.as_str()).collect::<Vec<_>>(),
            ["Home", "Work"] // by label, case-insensitively
        );
        assert!(feeds[0].last_sync_at.is_some());
        assert_eq!(feeds[1].source, "https://x/feed.ics");

        // Re-syncing under the same (kind, source) updates the row in place.
        svc.sync_feed("Zev Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, None)
            .unwrap();
        let feeds = svc.list_feeds().unwrap();
        assert_eq!(feeds.len(), 2);
        assert_eq!(feeds[1].label, "Zev Work");
    }

    #[test]
    fn an_attempt_is_recorded_whatever_the_answer_was() {
        use chrono::TimeZone;
        let svc = Service::open_in_memory().unwrap();
        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:e1@check",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "END:VEVENT",
        ]);
        let (feed_id, _) = svc
            .sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, None)
            .unwrap();

        // Pasting text is not a fetch. Nothing has asked this URL yet, so the
        // refresher calls the feed due the first time it runs — which is the
        // right answer for a URL feed the user typed in by hand.
        let pasted = svc.get_feed(feed_id).unwrap();
        assert!(pasted.last_sync_at.is_some());
        assert_eq!(pasted.last_checked_at, None);

        let asked = Utc.with_ymd_and_hms(2026, 11, 9, 8, 0, 0).unwrap();
        svc.mark_feed_checked(feed_id, asked).unwrap();
        assert_eq!(svc.get_feed(feed_id).unwrap().last_checked_at, Some(asked));

        // An hour later the server answers 304, so no import runs and no content
        // changed — yet the check stamp moves and the sync stamp does not. That
        // pair is what the refresh policy reads, and it is precisely why one
        // column could not serve: with only last_sync_at, a feed like this would
        // look never-looked-at and be fetched on every pass forever.
        let again = Utc.with_ymd_and_hms(2026, 11, 9, 9, 0, 0).unwrap();
        svc.mark_feed_checked(feed_id, again).unwrap();
        let feed = svc.get_feed(feed_id).unwrap();
        assert_eq!(feed.last_checked_at, Some(again));
        assert_eq!(feed.last_sync_at, pasted.last_sync_at);

        // Marking a feed that is gone is an error, not a silent no-op: the caller
        // recorded an attempt against a row it believed existed, and the feeds it
        // listed are stale.
        assert!(matches!(
            svc.mark_feed_checked(404, again),
            Err(crate::TomError::NotFound { .. })
        ));
    }

    #[test]
    fn meeting_create_pulls_new_action_items() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::Weekly)).unwrap();
        let m = svc
            .create_meeting(&MeetingDraft {
                channel: Some("meet".into()),
                fields: fields_with_other_notes("notes"),
                new_action_items: vec!["ship M2".into(), "   ".into()], // blank skipped
                ..meeting(p.id, "first")
            })
            .unwrap();
        assert_eq!(svc.open_item_count(p.id).unwrap(), 1);
        let items = svc.list_open_items_for_person(p.id).unwrap();
        assert_eq!(items[0].text, "ship M2");
        assert_eq!(items[0].source_meeting_id, Some(m.id));

        // Carry increments the count and links the clone.
        let carried = svc.carry_item(items[0].id).unwrap();
        assert_eq!(carried.carry_count, 1);
        assert!(carried.carried_from_id.is_some());
    }

    #[test]
    fn done_items_are_listable_and_reopenable() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        let a = svc.create_item(p.id, None, "fix bug").unwrap();
        let b = svc.create_item(p.id, None, "write post").unwrap();
        assert!(svc.list_done_items_for_person(p.id).unwrap().is_empty());

        svc.complete_item(a.id).unwrap();
        svc.complete_item(b.id).unwrap();
        // Most recently completed first (ties break on id DESC).
        let done_ids: Vec<i64> = svc
            .list_done_items_for_person(p.id)
            .unwrap()
            .iter()
            .map(|i| i.id)
            .collect();
        assert_eq!(done_ids, vec![b.id, a.id]);

        // Reopening leaves the done view and re-enters the open one.
        let reopened = svc.reopen_item(b.id).unwrap();
        assert_eq!(reopened.status.as_str(), "open");
        assert!(reopened.done_at.is_none());
        assert_eq!(
            svc.list_done_items_for_person(p.id)
                .unwrap()
                .iter()
                .map(|i| i.id)
                .collect::<Vec<_>>(),
            vec![a.id]
        );
        assert!(
            svc.list_open_items_for_person(p.id)
                .unwrap()
                .iter()
                .any(|i| i.id == b.id)
        );

        // Text edits round-trip; blank text is rejected.
        let edited = svc.edit_item_text(b.id, "write blog post").unwrap();
        assert_eq!(edited.text, "write blog post");
        assert!(matches!(
            svc.edit_item_text(b.id, "   "),
            Err(crate::TomError::Validation(_))
        ));
        // State guards: reopen needs done, complete needs open.
        assert!(matches!(
            svc.reopen_item(b.id),
            Err(crate::TomError::Validation(_))
        ));
        assert!(matches!(
            svc.complete_item(b.id).and_then(|_| svc.complete_item(b.id)),
            Err(crate::TomError::Validation(_))
        ));
    }

    #[test]
    fn item_comment_round_trips_and_blank_clears() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::Weekly)).unwrap();
        let i = svc.create_item(p.id, None, "ask for the keys").unwrap();

        // No note until one is set.
        assert_eq!(svc.get_item(i.id).unwrap().comment, None);

        // Setting one stores it, trimmed.
        let noted = svc.set_item_comment(i.id, "  waiting on the vault  ").unwrap();
        assert_eq!(noted.comment.as_deref(), Some("waiting on the vault"));

        // A blank after trim clears it back to the "no note" state.
        let cleared = svc.set_item_comment(i.id, "   ").unwrap();
        assert_eq!(cleared.comment, None);

        // A missing item is not found, not a silent no-op.
        assert!(matches!(
            svc.set_item_comment(404, "x"),
            Err(crate::TomError::NotFound { .. })
        ));
    }

    #[test]
    fn meeting_update_and_delete() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        let m = svc
            .create_meeting(&MeetingDraft {
                channel: Some("meet".into()),
                fields: fields_with_other_notes("notes"),
                new_action_items: vec!["ship it".into()],
                ..meeting(p.id, "kickoff")
            })
            .unwrap();

        let mut edited = m.clone();
        edited.summary = "renamed".into();
        edited.duration_min = Some(45);
        edited.channel = None;
        let after = svc.update_meeting(&edited).unwrap();
        assert_eq!(after.summary, "renamed");
        assert_eq!(after.duration_min, Some(45));
        assert_eq!(after.channel, None);
        assert_eq!(svc.get_meeting(m.id).unwrap().summary, "renamed");

        // A blank summary cannot be written back; an unknown id is a miss,
        // not a silent no-op.
        let mut blank = m.clone();
        blank.summary = "   ".into();
        assert!(matches!(
            svc.update_meeting(&blank),
            Err(crate::TomError::Validation(_))
        ));
        let mut ghost = m.clone();
        ghost.id = 999;
        assert!(matches!(
            svc.update_meeting(&ghost),
            Err(crate::TomError::NotFound { .. })
        ));

        svc.delete_meeting(m.id).unwrap();
        assert!(matches!(
            svc.get_meeting(m.id),
            Err(crate::TomError::NotFound { .. })
        ));
        assert!(matches!(
            svc.delete_meeting(m.id),
            Err(crate::TomError::NotFound { .. })
        ));
        // The item the meeting spawned outlives the meeting itself.
        assert_eq!(svc.open_item_count(p.id).unwrap(), 1);
    }

    #[test]
    fn service_is_cloneable_and_shares_state() {
        let svc = Service::open_in_memory().unwrap();
        let svc2 = svc.clone();
        svc2.create_person(&draft("Ada", Cadence::None)).unwrap();
        assert_eq!(svc.list_people(false).unwrap().len(), 1);
    }

    // --- search ---------------------------------------------------------------

    #[test]
    fn search_hits_people_meetings_and_items() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::None);
        d.notes = "loves coffee chats".into();
        let ada = svc.create_person(&d).unwrap();
        svc.create_meeting(&MeetingDraft {
            fields: fields_with_other_notes("ship the deck by friday"),
            new_action_items: vec!["send deck to bob".into()],
            ..meeting(ada.id, "Quarterly review")
        })
        .unwrap();

        let r = svc.search("deck", 10).unwrap();
        assert_eq!((r.people.len(), r.meetings.len(), r.items.len()), (0, 1, 1));
        assert!(r.meetings[0].snippet.contains("<mark>deck</mark>"));
        assert_eq!(r.items[0].item.text, "send deck to bob");

        // Words match as prefixes, across every indexed column.
        let r = svc.search("rev", 10).unwrap(); // "review" in the summary
        assert_eq!(r.meetings.len(), 1);
        let r = svc.search("cof", 10).unwrap(); // "coffee" in the person notes
        assert_eq!((r.people.len(), r.meetings.len(), r.items.len()), (1, 0, 0));
        assert_eq!(r.people[0].person.name, "Ada");

        // AND across words: no single row contains both "ship" and "bob".
        let r = svc.search("ship bob", 10).unwrap();
        assert_eq!((r.people.len(), r.meetings.len(), r.items.len()), (0, 0, 0));
        // A miss is an empty result, not an error.
        assert!(svc.search("xylophone", 10).unwrap().meetings.is_empty());
    }

    #[test]
    fn the_snippet_draws_from_the_part_that_matched() {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        // The UI suite's seed shape: the summary plus one note field
        // carrying the word, the other three fields blank.
        svc.create_meeting(&MeetingDraft {
            fields: fields_with_other_notes("Talked about the revenue deck"),
            ..meeting(ada.id, "Coffee chat")
        })
        .unwrap();

        let r = svc.search("revenue", 10).unwrap();
        // FTS5 indexed each column on its own and `snippet(-1)` drew from
        // the column with the most matches; the scan picks the same part,
        // so the summary and the blank fields do not leak into the snippet.
        assert_eq!(r.meetings[0].snippet, "Talked about the <mark>revenue</mark> deck");

        // A person's snippet comes from the matched column too — her name
        // holds no part of the word.
        let mut d = draft("Bob", Cadence::None);
        d.notes = "Follows the revenue pipeline".into();
        svc.create_person(&d).unwrap();
        let r = svc.search("revenue", 10).unwrap();
        assert_eq!(r.people[0].snippet, "Follows the <mark>revenue</mark> pipeline");
    }

    #[test]
    fn search_excludes_archived_people_but_keeps_history() {
        let svc = Service::open_in_memory().unwrap();
        let zoe = svc.create_person(&draft("Zoe", Cadence::None)).unwrap();
        svc.create_meeting(&meeting(zoe.id, "zoe wrap-up")).unwrap();
        svc.set_person_archived(zoe.id, true).unwrap();

        let r = svc.search("zoe", 10).unwrap();
        assert!(r.people.is_empty(), "archived people drop out of search");
        assert_eq!(r.meetings.len(), 1, "their history stays searchable");
    }

    #[test]
    fn search_query_punctuation_is_literal_text() {
        let svc = Service::open_in_memory().unwrap();
        let p = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        svc.create_meeting(&MeetingDraft {
            fields: fields_with_other_notes("deploy: v2!!"),
            ..meeting(p.id, "deploy party")
        })
        .unwrap();

        // Quotes/colons/bangs survive as token text; "deploy" still hits.
        let r = svc.search("\"deploy\": v2!!", 10).unwrap();
        assert_eq!(r.meetings.len(), 1);
        // Bare FTS5 operators are quoted away too — no syntax errors, no hits.
        let r = svc.search("AND OR NOT", 10).unwrap();
        assert_eq!(r.people.len() + r.meetings.len() + r.items.len(), 0);
    }

    #[test]
    fn blank_search_is_a_validation_error() {
        let svc = Service::open_in_memory().unwrap();
        assert!(matches!(
            svc.search("   ", 10),
            Err(crate::TomError::Validation(_))
        ));
    }

    #[test]
    fn export_covers_every_table() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.email = Some("ada@example.com".into());
        d.cadence_anchor = Some(date(2026, 11, 1));
        let ada = svc.create_person(&d).unwrap();
        let old = svc.create_person(&draft("Old", Cadence::None)).unwrap();
        svc.set_person_archived(old.id, true).unwrap();

        svc.create_meeting(&MeetingDraft {
            occurred_at: Utc::now() - Duration::days(2),
            duration_min: Some(30),
            new_action_items: vec!["ship it".into(), "document it".into()],
            ..meeting(ada.id, "sync")
        })
        .unwrap();
        let open = svc.list_open_items_for_person(ada.id).unwrap();
        assert_eq!(open.len(), 2);
        svc.complete_item(open[0].id).unwrap();

        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:e1@export",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "ATTENDEE:mailto:ada@example.com",
            "END:VEVENT",
        ]);
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, Some("etag-1"))
            .unwrap();
        // Ask it as well, so the export below is writing about a feed that has
        // both stamps and the one that must not appear is proving something.
        let feed_id = svc.list_feeds().unwrap()[0].id;
        svc.mark_feed_checked(feed_id, Utc::now()).unwrap();

        let exported = svc.export_json().unwrap();
        let v: serde_json::Value = serde_json::from_str(&exported).unwrap();
        assert_eq!(v["version"], 1);
        assert!(v["exported_at"].as_str().unwrap().ends_with('Z'));

        // Archived rows included — an export that quietly drops them is worse
        // than no export. Dates/enums use the wire formats, not serde derives.
        let people = v["people"].as_array().unwrap();
        assert_eq!(people.len(), 2);
        let ada_row = people.iter().find(|p| p["name"] == "Ada").unwrap();
        assert_eq!(ada_row["email"], "ada@example.com");
        assert_eq!(ada_row["cadence"], "weekly");
        assert_eq!(ada_row["cadence_anchor"], "2026-11-01");
        assert_eq!(ada_row["is_archived"], false);
        let old_row = people.iter().find(|p| p["name"] == "Old").unwrap();
        assert_eq!(old_row["is_archived"], true);

        assert_eq!(v["meetings"].as_array().unwrap().len(), 1);
        let items = v["action_items"].as_array().unwrap();
        assert_eq!(items.len(), 2);
        let done = items.iter().filter(|i| i["status"] == "done").count();
        assert_eq!(done, 1, "done and open rows both export");
        assert_eq!(items.iter().filter(|i| i["done_at"].is_string()).count(), 1);

        let feeds = v["calendar_feeds"].as_array().unwrap();
        assert_eq!(feeds.len(), 1);
        assert_eq!(feeds[0]["etag"], "etag-1");
        // The check stamp is the fetching machine's bookkeeping, not the data's,
        // so it stays out — which is also what keeps a version-1 file reading
        // identically in a build from before the column and one from after.
        assert!(feeds[0].get("last_checked_at").is_none(), "{}", feeds[0]);
        let events = v["calendar_events"].as_array().unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0]["attendees"][0], "ada@example.com");
        assert_eq!(events[0]["person_id"], ada.id);
    }

    #[test]
    fn export_restore_round_trips_series_time_and_skips() {
        let svc = Service::open_in_memory().unwrap();
        let mut d = draft("Ada", Cadence::Weekly);
        d.cadence_anchor = Some(date(2026, 7, 9));
        d.series_time = Some("10:30".into());
        let ada = svc.create_person(&d).unwrap();
        crate::repository::skips::skip(&svc.store(), ada.id, date(2026, 7, 16)).unwrap();
        crate::repository::skips::skip(&svc.store(), ada.id, date(2026, 7, 23)).unwrap();

        let exported = svc.export_json().unwrap();
        let v: serde_json::Value = serde_json::from_str(&exported).unwrap();
        let ada_row = v["people"].as_array().unwrap().iter().find(|p| p["name"] == "Ada").unwrap();
        assert_eq!(ada_row["series_time"], "10:30");
        let skipped = v["skipped_dates"].as_array().unwrap();
        assert_eq!(skipped.len(), 2);
        assert_eq!(skipped[0]["person_id"], ada.id);
        assert_eq!(skipped[0]["date"], "2026-07-16");
        assert_eq!(skipped[1]["date"], "2026-07-23");

        let fresh = Service::open_in_memory().unwrap();
        fresh.restore_json(&exported).unwrap();
        let p = fresh.get_person(ada.id).unwrap();
        assert_eq!(p.cadence, Cadence::Weekly);
        assert_eq!(p.cadence_anchor, Some(date(2026, 7, 9)));
        assert_eq!(p.series_time.as_deref(), Some("10:30"));
        let dates = crate::repository::skips::dates_for(&fresh.store(), ada.id).unwrap();
        assert_eq!(dates, vec![date(2026, 7, 16), date(2026, 7, 23)]);
    }

    #[test]
    fn the_first_launch_writes_the_schema_file_beside_the_store() {
        let dir = tempfile::TempDir::new().unwrap();
        let store = dir.path().join("nitrite");
        let svc = Service::open_file(&store).unwrap();

        // First launch: schema.json appears beside the store, holding the
        // built-in schema — and the reader answers it without a warning.
        let path = dir.path().join("schema.json");
        assert!(path.is_file(), "first launch must write schema.json");
        let (schema, warning) = svc.schema();
        assert_eq!(schema, Schema::default_schema());
        assert_eq!(warning, None);

        // A hand edit is what the next open answers — the file is never
        // rewritten over the user's words. Fjall holds an exclusive lock, so
        // the first service must go before the reopen (the pattern
        // `the_snapshot_undoes_a_restore_through_the_ordinary_restore_path`
        // uses).
        std::fs::write(
            &path,
            r#"{"fields": [{"key": "wins", "label": "Wins", "email": false}]}"#,
        )
        .unwrap();
        drop(svc);
        let reopened = Service::open_file(&store).unwrap();
        let (schema, warning) = reopened.schema();
        assert_eq!(warning, None);
        assert_eq!(schema.fields.len(), 1);
        assert_eq!(schema.fields[0].key, "wins");
    }

    #[test]
    fn a_refused_legacy_import_does_not_block_the_open() {
        // Junk where tom.db should be: the app opens without the import,
        // and the refusal's reason is recorded in `meta` — bricking the
        // open over a dead legacy file would strand the current database.
        let dir = tempfile::TempDir::new().unwrap();
        std::fs::write(dir.path().join("tom.db"), b"not a database").unwrap();
        let svc = Service::open_file(&dir.path().join("nitrite")).unwrap();
        let refusal = repository::import::legacy_refusal(&svc.store()).unwrap();
        assert!(refusal.is_some(), "the refusal must be recorded");
        // The store is usable: the open succeeded, and nothing was imported.
        assert!(svc.list_people(false).unwrap().is_empty());
    }

    #[test]
    fn deleting_a_meeting_clears_its_items_links() {
        // An item outliving its meeting's link is a dangling reference —
        // the app's own export would then fail restore validation on its
        // own backup — so the delete clears the links with the meeting.
        let svc = Service::open_in_memory().unwrap();
        let ada = svc.create_person(&draft("Ada", Cadence::None)).unwrap();
        let meeting = svc
            .create_meeting(&MeetingDraft {
                occurred_at: Utc.with_ymd_and_hms(2026, 10, 20, 10, 0, 0).unwrap(),
                new_action_items: vec!["ship it".into()],
                ..meeting(ada.id, "sync")
            })
            .unwrap();
        let item = svc
            .list_open_items_for_person(ada.id)
            .unwrap()
            .into_iter()
            .find(|i| i.text == "ship it")
            .unwrap();
        assert_eq!(item.source_meeting_id, Some(meeting.id));

        svc.delete_meeting(meeting.id).unwrap();
        let item = svc
            .list_open_items_for_person(ada.id)
            .unwrap()
            .into_iter()
            .find(|i| i.text == "ship it")
            .unwrap();
        assert_eq!(item.source_meeting_id, None, "the link goes with the meeting");
    }

    #[test]
    fn a_sync_that_would_overflow_the_storage_quotas_is_refused() {
        // A feed that keeps minting uids must not grow the store without
        // bound: a batch past the per-feed cap refuses whole, before the
        // transaction, and the store keeps what it had.
        let svc = Service::open_in_memory().unwrap();
        let ics = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:seed@quota",
            "SUMMARY:1:1",
            "DTSTART:20270101T090000Z",
            "END:VEVENT",
        ]);
        let (feed_id, _) = svc
            .sync_feed("Work", FeedSourceKind::Url, "https://x/quota.ics", &ics, None)
            .unwrap();

        let base = NaiveDate::from_ymd_opt(2027, 1, 1)
            .unwrap()
            .and_hms_opt(9, 0, 0)
            .unwrap()
            .and_utc();
        let events: Vec<crate::domain::ParsedEvent> = (0..=calendar::FEED_EVENT_QUOTA)
            .map(|i| crate::domain::ParsedEvent {
                uid: format!("u{i}"),
                summary: "1:1".into(),
                attendees: Vec::new(),
                start_at: base + chrono::Duration::hours(i as i64),
                end_at: None,
            })
            .collect();
        let err = calendar::upsert_events(&svc.store(), feed_id, &events)
            .unwrap_err()
            .to_string();
        assert!(err.contains("refused"), "{err}");
        // The refusal is whole: the one seeded event stands, nothing new landed.
        assert_eq!(calendar::list_events_all(&svc.store()).unwrap().len(), 1);
    }

    #[test]
    fn a_non_growing_sync_still_works_on_an_over_quota_store() {
        // The quota governs the events a sync would *add*: a store an older
        // version grew past the cap keeps updating its own events — refusing
        // a sync that adds nothing would freeze the user out of their own
        // calendar.
        let svc = Service::open_in_memory().unwrap();
        let feed_id =
            calendar::upsert_feed(&svc.store(), "Work", FeedSourceKind::Url, "https://x/over.ics")
                .unwrap();

        // Grow the feed past the per-feed cap the ordinary door allows, the
        // way an older version could: whole documents, inserted directly.
        let base = NaiveDate::from_ymd_opt(2027, 1, 1)
            .unwrap()
            .and_hms_opt(9, 0, 0)
            .unwrap()
            .and_utc();
        svc.store().transaction(|tx| {
            let events = tx.collection(crate::db::CALENDAR_EVENTS)?;
            for i in 0..=calendar::FEED_EVENT_QUOTA {
                let ev = crate::domain::CalendarEvent {
                    id: i,
                    feed_id,
                    uid: format!("u{i}"),
                    person_id: None,
                    summary: "1:1".into(),
                    attendees: Vec::new(),
                    start_at: base + chrono::Duration::hours(i as i64),
                    end_at: None,
                    kind: EventKind::Feed,
                };
                events.insert(calendar::event_to_doc(&ev)?)?;
            }
            Ok(())
        })
        .unwrap();

        // Re-sync three of the feed's own events: every uid already stored,
        // nothing added. The sync updates and succeeds.
        let batch: Vec<crate::domain::ParsedEvent> = (0..3)
            .map(|i| crate::domain::ParsedEvent {
                uid: format!("u{i}"),
                summary: "1:1".into(),
                attendees: Vec::new(),
                start_at: base + chrono::Duration::hours(i as i64),
                end_at: None,
            })
            .collect();
        let report = calendar::upsert_events(&svc.store(), feed_id, &batch).unwrap();
        assert_eq!(report.inserted, 0);
        assert_eq!(report.updated, 3);

        // A *growing* sync still refuses on the over-quota store: the quota
        // governs growth, not existence.
        let mut growing = batch;
        growing.push(crate::domain::ParsedEvent {
            uid: "brand-new".into(),
            summary: "1:1".into(),
            attendees: Vec::new(),
            start_at: base,
            end_at: None,
        });
        let err = calendar::upsert_events(&svc.store(), feed_id, &growing)
            .unwrap_err()
            .to_string();
        assert!(err.contains("refused"), "{err}");
    }

    #[test]
    fn a_whitespace_padded_source_is_the_same_feed_for_the_quota_preflight() {
        // The upsert stores the trimmed source, so the preflight must match
        // the same normalized string: a source differing only in surrounding
        // whitespace resolves to the stored feed, and a re-sync that adds
        // nothing is not counted as growth — even on a store over the quota.
        let svc = Service::open_in_memory().unwrap();
        let feed_id =
            calendar::upsert_feed(&svc.store(), "Work", FeedSourceKind::Url, "https://x/over.ics")
                .unwrap();
        let base = NaiveDate::from_ymd_opt(2027, 1, 1)
            .unwrap()
            .and_hms_opt(9, 0, 0)
            .unwrap()
            .and_utc();
        svc.store().transaction(|tx| {
            let events = tx.collection(crate::db::CALENDAR_EVENTS)?;
            for i in 0..=calendar::FEED_EVENT_QUOTA {
                let ev = crate::domain::CalendarEvent {
                    id: i,
                    feed_id,
                    uid: format!("u{i}"),
                    person_id: None,
                    summary: "1:1".into(),
                    attendees: Vec::new(),
                    start_at: base + chrono::Duration::hours(i as i64),
                    end_at: None,
                    kind: EventKind::Feed,
                };
                events.insert(calendar::event_to_doc(&ev)?)?;
            }
            Ok(())
        })
        .unwrap();

        // The batch is every stored uid — growth only if the preflight fails
        // to see the feed: on the untrimmed source the row is gone from its
        // eyes and all 10_001 count as new, past the per-feed cap.
        let events: Vec<crate::domain::ParsedEvent> = (0..=calendar::FEED_EVENT_QUOTA)
            .map(|i| crate::domain::ParsedEvent {
                uid: format!("u{i}"),
                summary: "1:1".into(),
                attendees: Vec::new(),
                start_at: base + chrono::Duration::hours(i as i64),
                end_at: None,
            })
            .collect();
        calendar::check_sync_quota(&svc.store(), FeedSourceKind::Url, " https://x/over.ics ", &events)
            .unwrap();
    }

    #[test]
    fn a_refused_sync_leaves_the_store_untouched() {
        // The quota gate runs before the feed row is touched: the by-source
        // door's refusal is whole. A batch past the cap leaves no new feed
        // behind — and no relabelled existing one either, the gate preceding
        // both the insert and the update.
        let svc = Service::open_in_memory().unwrap();
        let events: Vec<String> = (0..=calendar::FEED_EVENT_QUOTA)
            .map(|i| {
                format!(
                    "BEGIN:VEVENT\r\nUID:u{i}@big\r\nSUMMARY:1:1\r\nDTSTART:20270101T090000Z\r\nEND:VEVENT"
                )
            })
            .collect();
        let ics = format!("BEGIN:VCALENDAR\r\n{}\r\nEND:VCALENDAR", events.join("\r\n"));
        let err = svc
            .sync_feed("Work", FeedSourceKind::Url, "https://x/big.ics", &ics, None)
            .unwrap_err()
            .to_string();
        assert!(err.contains("refused"), "{err}");
        assert!(svc.list_feeds().unwrap().is_empty(), "no feed was left behind");
        assert!(calendar::list_events_all(&svc.store()).unwrap().is_empty());
    }

    #[test]
    fn sync_feed_into_syncs_an_existing_feed_and_refuses_a_gone_one() {
        // The refresh path's door: sync by id, never by upsert-by-source.
        let svc = Service::open_in_memory().unwrap();
        let first = vcalendar(&[
            "BEGIN:VEVENT",
            "UID:a@into",
            "SUMMARY:1:1",
            "DTSTART:20270101T090000Z",
            "END:VEVENT",
        ]);
        let (feed_id, report) = svc
            .sync_feed("Work", FeedSourceKind::Url, "https://x/into.ics", &first, None)
            .unwrap();
        assert_eq!(report.inserted, 1);

        let second = first.replace("a@into", "b@into");
        let report = svc.sync_feed_into(feed_id, &second, Some("etag-2")).unwrap();
        assert_eq!(report.inserted, 1);
        assert_eq!(svc.get_feed(feed_id).unwrap().etag.as_deref(), Some("etag-2"));

        // A feed that is gone refuses: stale bytes never resurrect it —
        // the by-source upsert would, and that is exactly what a restore
        // landing mid-fetch must not run into.
        let err = svc.sync_feed_into(999, &first, None).unwrap_err().to_string();
        assert!(err.contains("not found"), "{err}");
    }
}
