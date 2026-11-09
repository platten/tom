//! Mirror declarations for `tom_core` types that cross the wire.
//!
//! Codegen cannot see the real definitions (they live in another crate), so it
//! would fall back to opaque handles. The `#[frb(mirror(Name))]` dummies below
//! give it the field/variant layout to generate plain data classes and codecs
//! from; the macro keeps them compiled as (unused) definitions, and codegen
//! re-keys each one to `Name`.
//!
//! The layout contract: the real type must be `pub use`d here under its real
//! name, so the paths codegen writes (`crate::api::mirrors::Person`) resolve
//! to it; and each dummy must field-for-field — same names, same order, same
//! types — duplicate the real definition. Generated static field checks make a
//! drift a compile error, not a wire corruption.

#![allow(dead_code)]

use flutter_rust_bridge::frb;

pub use tom_core::domain::{
    ActionItem, CalendarEvent, CalendarFeed, Cadence, FeedSourceKind, ItemStatus, Meeting, Person,
};
pub use tom_core::service::{
    DueEntry, ImportReport, ItemHit, MeetingDraft, MeetingHit, PersonDraft, PersonHit,
    RestorePreview, RestoreReport, SearchResults, TableCounts,
};

// Enums ---------------------------------------------------------------------

#[frb(mirror(Cadence))]
pub enum CadenceDef {
    None,
    Weekly,
    Biweekly,
    Monthly,
}

#[frb(mirror(ItemStatus))]
pub enum ItemStatusDef {
    Open,
    Done,
    Carried,
}

#[frb(mirror(FeedSourceKind))]
pub enum FeedSourceKindDef {
    Url,
    File,
}

// Entities ------------------------------------------------------------------

#[frb(mirror(Person))]
pub struct PersonDef {
    pub id: i64,
    pub name: String,
    pub email: Option<String>,
    pub team: Option<String>,
    pub cadence: Cadence,
    pub cadence_anchor: Option<chrono::NaiveDate>,
    pub color_seed: i64,
    pub notes: String,
    pub is_archived: bool,
    pub created_at: chrono::DateTime<chrono::Utc>,
    pub updated_at: chrono::DateTime<chrono::Utc>,
}

#[frb(mirror(Meeting))]
pub struct MeetingDef {
    pub id: i64,
    pub person_id: i64,
    pub occurred_at: chrono::DateTime<chrono::Utc>,
    pub duration_min: Option<i64>,
    pub channel: Option<String>,
    pub summary: String,
    pub notes_md: String,
    pub created_at: chrono::DateTime<chrono::Utc>,
    pub updated_at: chrono::DateTime<chrono::Utc>,
}

#[frb(mirror(ActionItem))]
pub struct ActionItemDef {
    pub id: i64,
    pub person_id: i64,
    pub source_meeting_id: Option<i64>,
    pub text: String,
    pub status: ItemStatus,
    pub carried_from_id: Option<i64>,
    pub carry_count: i64,
    pub pinned: bool,
    pub done_at: Option<chrono::DateTime<chrono::Utc>>,
    pub created_at: chrono::DateTime<chrono::Utc>,
    pub updated_at: chrono::DateTime<chrono::Utc>,
}

#[frb(mirror(CalendarFeed))]
pub struct CalendarFeedDef {
    pub id: i64,
    pub label: String,
    pub source_kind: FeedSourceKind,
    pub source: String,
    pub etag: Option<String>,
    pub last_sync_at: Option<chrono::DateTime<chrono::Utc>>,
    /// When the source was last asked — see `Tom::mark_feed_checked`. The feeds
    /// screen shows both stamps, because "changed then" and "looked then" are
    /// different answers once a feed starts answering 304.
    pub last_checked_at: Option<chrono::DateTime<chrono::Utc>>,
}

#[frb(mirror(CalendarEvent))]
pub struct CalendarEventDef {
    pub id: i64,
    pub feed_id: i64,
    pub uid: String,
    pub person_id: Option<i64>,
    pub summary: String,
    pub attendees: Vec<String>,
    pub start_at: chrono::DateTime<chrono::Utc>,
    pub end_at: Option<chrono::DateTime<chrono::Utc>>,
}

// Drafts (input) -------------------------------------------------------------

#[frb(mirror(PersonDraft))]
pub struct PersonDraftDef {
    pub name: String,
    pub email: Option<String>,
    pub team: Option<String>,
    pub cadence: Cadence,
    pub cadence_anchor: Option<chrono::NaiveDate>,
    pub notes: String,
}

#[frb(mirror(MeetingDraft))]
pub struct MeetingDraftDef {
    pub person_id: i64,
    pub occurred_at: chrono::DateTime<chrono::Utc>,
    pub duration_min: Option<i64>,
    pub channel: Option<String>,
    pub summary: String,
    pub notes_md: String,
    pub new_action_items: Vec<String>,
}

// Reports and hits -----------------------------------------------------------

#[frb(mirror(ImportReport))]
pub struct ImportReportDef {
    pub inserted: i64,
    pub updated: i64,
}

#[frb(mirror(DueEntry))]
pub struct DueEntryDef {
    pub person_id: i64,
    pub name: String,
    pub last_met: Option<chrono::NaiveDate>,
    pub due_on: chrono::NaiveDate,
}

#[frb(mirror(PersonHit))]
pub struct PersonHitDef {
    pub person: Person,
    pub snippet: String,
}

#[frb(mirror(MeetingHit))]
pub struct MeetingHitDef {
    pub meeting: Meeting,
    pub snippet: String,
}

#[frb(mirror(ItemHit))]
pub struct ItemHitDef {
    pub item: ActionItem,
    pub snippet: String,
}

#[frb(mirror(SearchResults))]
pub struct SearchResultsDef {
    pub people: Vec<PersonHit>,
    pub meetings: Vec<MeetingHit>,
    pub items: Vec<ItemHit>,
}

// Backup ---------------------------------------------------------------------

/// One table-by-table row count, used both for "what this file would write"
/// and "what is here now", which is why the restore confirmation can show the
/// two side by side.
#[frb(mirror(TableCounts))]
pub struct TableCountsDef {
    pub people: i64,
    pub meetings: i64,
    pub action_items: i64,
    pub calendar_feeds: i64,
    pub calendar_events: i64,
}

/// A restore preview: `exported_at` is the file's own stamp, as text — the
/// dialog formats it, and `None` means the file carried no stamp.
#[frb(mirror(RestorePreview))]
pub struct RestorePreviewDef {
    pub exported_at: Option<String>,
    pub counts: TableCounts,
}

/// What a restore did. `backup_path` is where the copy of the replaced database
/// went — the app reads it back to offer an undo, and shows it so the user knows
/// the copy exists even after this process is gone.
#[frb(mirror(RestoreReport))]
pub struct RestoreReportDef {
    pub counts: TableCounts,
    pub backup_path: Option<String>,
}
