//! Domain types. Timestamps cross FFI as ISO-8601 UTC strings
//! (`YYYY-MM-DDTHH:MM:SSZ`); dates as `YYYY-MM-DD`.

use std::str::FromStr;

use chrono::{DateTime, NaiveDate, Utc};
use serde::{Deserialize, Serialize};

use crate::error::{Result, TomError};

pub const DATETIME_FMT: &str = "%Y-%m-%dT%H:%M:%SZ";
pub const DATE_FMT: &str = "%Y-%m-%d";

pub fn fmt_dt(dt: DateTime<Utc>) -> String {
    dt.format(DATETIME_FMT).to_string()
}

pub fn fmt_date(d: NaiveDate) -> String {
    d.format(DATE_FMT).to_string()
}

pub fn parse_dt(s: &str) -> Result<DateTime<Utc>> {
    Ok(DateTime::parse_from_rfc3339(s)?.with_timezone(&Utc))
}

pub fn parse_date(s: &str) -> Result<NaiveDate> {
    Ok(NaiveDate::parse_from_str(s, DATE_FMT)?)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Cadence {
    None,
    Weekly,
    Biweekly,
    Monthly,
}

impl Cadence {
    pub fn as_str(self) -> &'static str {
        match self {
            Cadence::None => "none",
            Cadence::Weekly => "weekly",
            Cadence::Biweekly => "biweekly",
            Cadence::Monthly => "monthly",
        }
    }

    /// Interval in days for week-based cadences; `None` for weekly-granularity
    /// cadences (monthly handled by calendar arithmetic) and `None` cadence.
    pub fn interval_days(self) -> Option<i64> {
        match self {
            Cadence::Weekly => Some(7),
            Cadence::Biweekly => Some(14),
            _ => None,
        }
    }
}

impl FromStr for Cadence {
    type Err = TomError;

    fn from_str(s: &str) -> Result<Self> {
        match s {
            "none" => Ok(Cadence::None),
            "weekly" => Ok(Cadence::Weekly),
            "biweekly" => Ok(Cadence::Biweekly),
            "monthly" => Ok(Cadence::Monthly),
            other => Err(TomError::Validation(format!("unknown cadence: {other}"))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ItemStatus {
    Open,
    Done,
    Carried,
}

impl ItemStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            ItemStatus::Open => "open",
            ItemStatus::Done => "done",
            ItemStatus::Carried => "carried",
        }
    }
}

impl FromStr for ItemStatus {
    type Err = TomError;

    fn from_str(s: &str) -> Result<Self> {
        match s {
            "open" => Ok(ItemStatus::Open),
            "done" => Ok(ItemStatus::Done),
            "carried" => Ok(ItemStatus::Carried),
            other => Err(TomError::Validation(format!("unknown item status: {other}"))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FeedSourceKind {
    Url,
    File,
}

impl FeedSourceKind {
    pub fn as_str(self) -> &'static str {
        match self {
            FeedSourceKind::Url => "url",
            FeedSourceKind::File => "file",
        }
    }
}

impl FromStr for FeedSourceKind {
    type Err = TomError;

    fn from_str(s: &str) -> Result<Self> {
        match s {
            "url" => Ok(FeedSourceKind::Url),
            "file" => Ok(FeedSourceKind::File),
            other => Err(TomError::Validation(format!("unknown feed source kind: {other}"))),
        }
    }
}

/// A deterministic 0..360 hue seed derived from a name, used by the UI to
/// colour avatars consistently across restarts.
pub fn color_seed_for(name: &str) -> i64 {
    let mut acc: i64 = 0;
    for ch in name.chars() {
        acc = (acc * 31 + i64::from(ch as u32)) % 360;
    }
    acc
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Person {
    pub id: i64,
    pub name: String,
    pub email: Option<String>,
    pub team: Option<String>,
    pub cadence: Cadence,
    pub cadence_anchor: Option<NaiveDate>,
    /// The series' wall-clock hour, "HH:MM". `None` means the default,
    /// applied at read time when occurrences are generated.
    pub series_time: Option<String>,
    pub color_seed: i64,
    pub notes: String,
    pub is_archived: bool,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

/// One note field of a 1:1, as the meeting's own snapshot of the schema: the
/// stable `key` documents store, the `label` shown as the section heading,
/// `email` — whether this field may be emailed out in the recap — and the raw
/// value. A meeting carries its own copy of all three metadata fields, taken
/// when it was recorded and frozen thereafter: editing the schema file changes
/// only newly recorded meetings, and an old meeting keeps showing the labels
/// and the emailability it was recorded with.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MeetingField {
    pub key: String,
    pub label: String,
    pub email: bool,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Meeting {
    pub id: i64,
    pub person_id: i64,
    pub occurred_at: DateTime<Utc>,
    pub duration_min: Option<i64>,
    pub channel: Option<String>,
    pub summary: String,
    /// The note fields of a 1:1, in display order — the schema's fields when
    /// the meeting was recorded, snapshotted and frozen ever since. All ride
    /// raw — blank means "nothing written there", the same state a field has
    /// always had.
    pub fields: Vec<MeetingField>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionItem {
    pub id: i64,
    pub person_id: i64,
    pub source_meeting_id: Option<i64>,
    pub text: String,
    pub status: ItemStatus,
    /// The item's one free-form note; `None` is "no note" (a cleared field
    /// is written back as `NULL`, so "cleared" and "never had one" match).
    pub comment: Option<String>,
    pub carried_from_id: Option<i64>,
    pub carry_count: i64,
    pub pinned: bool,
    pub done_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CalendarFeed {
    pub id: i64,
    pub label: String,
    pub source_kind: FeedSourceKind,
    pub source: String,
    pub etag: Option<String>,
    pub last_sync_at: Option<DateTime<Utc>>,
    /// When this feed's source was last *asked*, whatever it answered. The
    /// difference from `last_sync_at` is the whole reason both exist: an import
    /// stamp says "the content changed then", a check stamp says "we looked
    /// then" — and a feed that answers 304, or 500, for a month only has the
    /// second one. See `repository::calendar::mark_feed_checked`.
    pub last_checked_at: Option<DateTime<Utc>>,
}

/// What an event is: a feed's row, a hand-scheduled local row, or a computed
/// occurrence of a series. The app's doors branch on it — a recurring 1:1 is
/// not editable (edit the series), not deletable (skip the day), and a feed's
/// row is not deletable here (cancel it in that calendar) — so the kind is
/// part of the row the reads hand up, never a second lookup.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EventKind {
    Feed,
    Local,
    Recurring,
}

impl EventKind {
    pub fn as_str(self) -> &'static str {
        match self {
            EventKind::Feed => "feed",
            EventKind::Local => "local",
            EventKind::Recurring => "recurring",
        }
    }
}

impl FromStr for EventKind {
    type Err = TomError;

    fn from_str(s: &str) -> Result<Self> {
        match s {
            "feed" => Ok(EventKind::Feed),
            "local" => Ok(EventKind::Local),
            "recurring" => Ok(EventKind::Recurring),
            other => Err(TomError::Validation(format!("unknown event kind: {other}"))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CalendarEvent {
    pub id: i64,
    pub feed_id: i64,
    pub uid: String,
    pub person_id: Option<i64>,
    pub summary: String,
    /// All attendee identifiers (emails or plain names), lower-cased.
    pub attendees: Vec<String>,
    pub start_at: DateTime<Utc>,
    pub end_at: Option<DateTime<Utc>>,
    pub kind: EventKind,
}

/// An event as produced by the ICS parser, before persistence and person matching.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedEvent {
    pub uid: String,
    pub summary: String,
    pub attendees: Vec<String>,
    pub start_at: DateTime<Utc>,
    pub end_at: Option<DateTime<Utc>>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fmt_parse_roundtrip_datetime_and_date() {
        let now = chrono::TimeZone::with_ymd_and_hms(&chrono::Utc, 2026, 11, 9, 14, 30, 0)
            .unwrap();
        assert_eq!(fmt_dt(now), "2026-11-09T14:30:00Z");
        assert_eq!(parse_dt("2026-11-09T14:30:00Z").unwrap(), now);

        let d = chrono::NaiveDate::from_ymd_opt(2026, 2, 28).unwrap();
        assert_eq!(fmt_date(d), "2026-02-28");
        assert_eq!(parse_date("2026-02-28").unwrap(), d);
    }

    #[test]
    fn parse_rejects_garbage() {
        assert!(matches!(
            parse_dt("not-a-date"),
            Err(TomError::Time(_))
        ));
        assert!(matches!(
            parse_date("28/02/2026"),
            Err(TomError::Time(_))
        ));
    }

    #[test]
    fn cadence_str_roundtrip_and_interval() {
        for c in [Cadence::None, Cadence::Weekly, Cadence::Biweekly, Cadence::Monthly] {
            assert_eq!(Cadence::from_str(c.as_str()).unwrap(), c);
        }
        assert_eq!(Cadence::Weekly.interval_days(), Some(7));
        assert_eq!(Cadence::Biweekly.interval_days(), Some(14));
        assert_eq!(Cadence::Monthly.interval_days(), None);
        assert_eq!(Cadence::None.interval_days(), None);
        assert!(matches!(Cadence::from_str("daily"), Err(TomError::Validation(_))));
    }

    #[test]
    fn status_str_roundtrip() {
        for s in [ItemStatus::Open, ItemStatus::Done, ItemStatus::Carried] {
            assert_eq!(ItemStatus::from_str(s.as_str()).unwrap(), s);
        }
        assert!(matches!(
            ItemStatus::from_str("wip"),
            Err(TomError::Validation(_))
        ));
    }

    #[test]
    fn feed_kind_str_roundtrip() {
        for k in [FeedSourceKind::Url, FeedSourceKind::File] {
            assert_eq!(FeedSourceKind::from_str(k.as_str()).unwrap(), k);
        }
        assert!(matches!(
            FeedSourceKind::from_str("ftp"),
            Err(TomError::Validation(_))
        ));
    }

    #[test]
    fn wire_serde_shapes_the_cross_language_contract() {
        // The Swift side decodes exactly these shapes: enums as the same
        // lowercase strings `as_str` writes, dates as YYYY-MM-DD, timestamps
        // as ISO-8601 UTC. Drift here breaks the app without any compile error.
        let person = Person {
            id: 1,
            name: "Ada".into(),
            email: None,
            team: None,
            cadence: Cadence::Biweekly,
            cadence_anchor: chrono::NaiveDate::from_ymd_opt(2026, 2, 28),
            series_time: Some("10:30".into()),
            color_seed: 7,
            notes: String::new(),
            is_archived: false,
            created_at: chrono::TimeZone::with_ymd_and_hms(&chrono::Utc, 2026, 11, 9, 14, 30, 0)
                .unwrap(),
            updated_at: chrono::TimeZone::with_ymd_and_hms(&chrono::Utc, 2026, 11, 9, 14, 30, 0)
                .unwrap(),
        };
        let text = serde_json::to_string(&person).unwrap();
        assert!(text.contains("\"cadence\":\"biweekly\""), "{text}");
        assert!(text.contains("\"cadence_anchor\":\"2026-02-28\""), "{text}");
        assert!(
            text.contains("\"created_at\":\"2026-11-09T14:30:00Z\""),
            "{text}"
        );
        let back: Person = serde_json::from_str(&text).unwrap();
        assert_eq!(back, person);

        // Same lowercase strings as `as_str`/`FromStr` — one vocabulary.
        assert_eq!(
            serde_json::to_string(&ItemStatus::Carried).unwrap(),
            "\"carried\""
        );
        assert_eq!(
            serde_json::to_string(&FeedSourceKind::Url).unwrap(),
            "\"url\""
        );
        let status: ItemStatus = serde_json::from_str("\"done\"").unwrap();
        assert_eq!(status, ItemStatus::Done);
    }

    #[test]
    fn color_seed_deterministic_and_bounded() {
        let a = color_seed_for("Alice");
        let b = color_seed_for("Alice");
        assert_eq!(a, b);
        assert!((0..360).contains(&a));
        assert_ne!(a, color_seed_for("Bob"));
        // empty name must not panic
        assert_eq!(color_seed_for(""), 0);
    }
}
