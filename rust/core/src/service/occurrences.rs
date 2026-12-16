//! The series' occurrences, computed.
//!
//! A recurring 1:1 is not stored: it is the person's cadence, a start day, and
//! an hour, and an occurrence is what those three say about one day. Nothing
//! here writes to the database — the service composes the results into the
//! event reads — and nothing here stores, because a row per occurrence would
//! be a second source of truth that could drift from the person it was
//! generated from. The same three values, run again, say the same thing.

use chrono::{
    Days, DateTime, Datelike, Local, LocalResult, Months, NaiveDate, Offset, TimeZone, TimeDelta,
    Utc,
};

use crate::domain::{CalendarEvent, Cadence, Person, fmt_date};

/// The default hour a series with no stored time rings at. Read-time only: a
/// NULL column and an old file both land here without a backfill.
pub const DEFAULT_SERIES_TIME: &str = "09:00";

/// The day the series started: the anchor, or — for a person created before
/// anchors existed — the day they were created. One effective start, used by
/// generation, the detail line, and the form's prefill, so the three can never
/// schedule different first meetings.
pub fn start_of(person: &Person) -> NaiveDate {
    person
        .cadence_anchor
        .unwrap_or_else(|| person.created_at.date_naive())
}

/// One step of the series: weekly +7 days, biweekly +14, monthly +1 month with
/// the day clamped to the month's length (a series that started on the 31st
/// meets on the last day of the short months, not the 31st of nothing).
fn step(cadence: Cadence, date: NaiveDate, anchor_day: u32) -> Option<NaiveDate> {
    match cadence {
        Cadence::Weekly => date.checked_add_days(Days::new(7)),
        Cadence::Biweekly => date.checked_add_days(Days::new(14)),
        Cadence::Monthly => {
            let next = date.checked_add_months(Months::new(1))?;
            // The month's last day, the honest way: the 1st of the following
            // month, back one.
            let last_day = (next
                .with_day(1)?
                .checked_add_months(Months::new(1))?
                - TimeDelta::days(1))
            .day();
            next.with_day(anchor_day.min(last_day))
        }
        Cadence::None => None,
    }
}

/// The series' dates in `[first, last]` (inclusive both ends — the service
/// hands the window's local day range in, so the day after the last cell never
/// draws), oldest first, the skipped ones left out. Cadence `None` and
/// archived persons generate nothing.
pub fn dates_in_window(
    person: &Person,
    skipped: &[NaiveDate],
    first: NaiveDate,
    last: NaiveDate,
) -> Vec<NaiveDate> {
    if person.cadence == Cadence::None || person.is_archived || first > last {
        return Vec::new();
    }
    let start = start_of(person);
    let anchor_day = start.day();
    let mut out = Vec::new();
    let mut d = start;
    // Generation walks forward from the start; a window that begins years in
    // has a bounded walk only if the start is bounded behind it, and it is —
    // a series starts on a real day. Skip forward while the step is still
    // behind the window so a decade-old start does not get counted day by day.
    while d < first {
        d = match step(person.cadence, d, anchor_day) {
            Some(next) => next,
            None => return out,
        };
    }
    while d <= last {
        if !skipped.contains(&d) {
            out.push(d);
        }
        d = match step(person.cadence, d, anchor_day) {
            Some(next) => next,
            None => break,
        };
    }
    out
}

/// The first generated occurrence date on or after `date`: raw generation,
/// skips ignored. A series whose start lies ahead still answers — the first
/// occurrence is that start — and a cadence-less person answers nothing.
pub fn first_on_or_after(person: &Person, date: NaiveDate) -> Option<NaiveDate> {
    if person.cadence == Cadence::None || person.is_archived {
        return None;
    }
    let anchor_day = start_of(person).day();
    let mut d = start_of(person);
    while d < date {
        d = step(person.cadence, d, anchor_day)?;
    }
    Some(d)
}

/// The first generated occurrence date strictly after `date`: raw generation,
/// skips ignored. The due queue's settlement window is `[d, next_after(d))` —
/// a meeting settles the slot it fell into, and a skip is nobody's slot at
/// all, so the window must not ask the skip table for its shape.
pub fn next_after(person: &Person, date: NaiveDate) -> Option<NaiveDate> {
    if person.cadence == Cadence::None {
        return None;
    }
    let anchor_day = start_of(person).day();
    let mut d = start_of(person);
    while d <= date {
        d = step(person.cadence, d, anchor_day)?;
    }
    Some(d)
}

/// The instant an occurrence rings: the wall-clock hour on that day, composed
/// in the machine's local zone (a 09:00 1:1 is 09:00 on the user's clock,
/// whatever the UTC offset says) and taken at its earliest — a DST fallback
/// maps the wall time to one instant, and the earliest is the one the day
/// actually had.
pub fn compose(date: NaiveDate, series_time: Option<&str>) -> DateTime<Utc> {
    // Read-time tolerance, the way `start_of` treats a missing anchor: an
    // unparsable stored time reads as absent and composes at the default, so
    // a hand-edited store document cannot panic a read.
    let (h, m) = parse_time(series_time.unwrap_or(DEFAULT_SERIES_TIME))
        .or_else(|| parse_time(DEFAULT_SERIES_TIME))
        .expect("the default is a constant in HH:MM shape");
    compose_in_zone(Local, date, h, m)
}

/// Composing a wall time in `tz`, tolerating the one wall time a day may not
/// have: a spring-forward DST gap (America/New_York at 2026-03-08 02:30, say)
/// makes `from_local_datetime` answer `None`, and the old code panicked there
/// — one 1:1 at a strange hour would crash every read of the series. The
/// fallback reads the day's offset at noon (a time every real zone has) and
/// applies it to the wall time: the occurrence rings at the instant that
/// offset makes the wall time, one hour off on the gap day instead of not at
/// all. A zone that skipped a whole day (Pacific/Apia, 2011-12-30) has no
/// noon either; there the wall time is read as UTC — a last resort, never a
/// panic.
fn compose_in_zone<Tz: TimeZone>(tz: Tz, date: NaiveDate, h: u32, m: u32) -> DateTime<Utc> {
    // `parse_time` range-checks the hour and minute, so this construction
    // cannot fail for anything that reached it through `compose`.
    let naive = date.and_hms_opt(h, m, 0).expect("parse_time range-checked h and m");
    match tz.from_local_datetime(&naive) {
        LocalResult::None => {
            let noon = date.and_hms_opt(12, 0, 0).unwrap();
            let offset = match tz.from_local_datetime(&noon) {
                LocalResult::Single(dt) => dt.offset().fix(),
                LocalResult::Ambiguous(earlier, _) => earlier.offset().fix(),
                LocalResult::None => chrono::FixedOffset::east_opt(0).unwrap(),
            };
            offset
                .from_local_datetime(&naive)
                .single()
                .expect("a fixed offset gives every wall time one moment")
                .with_timezone(&Utc)
        }
        result => result
            .earliest()
            .expect("a wall time the zone did not skip has a moment")
            .with_timezone(&Utc),
    }
}

/// A stored wall-clock hour read tolerantly: `Some((hour, minute))` only for
/// a well-formed `HH:MM` inside the day's range, `None` for anything else —
/// validation lives at the writers, and a read must not panic over a document
/// the writers never saw.
fn parse_time(time: &str) -> Option<(u32, u32)> {
    let (h, m) = time.split_once(':')?;
    let h: u32 = h.parse().ok()?;
    let m: u32 = m.parse().ok()?;
    if h > 23 || m > 59 {
        return None;
    }
    Some((h, m))
}

/// A stable id for an occurrence, negative so it can never collide with a
/// row id (rows count up from 1; these count down), a pure function of the
/// person and the day, so two reads of the same series give the same id —
/// which is what lets a notification armed for a date survive a refresh.
pub fn event_id(person_id: i64, date: NaiveDate) -> i64 {
    // person_id is positive and a calendar day's CE number is positive, so the
    // key is a non-negative i64; one complement maps it to a stable negative
    // id (-(key+1)) with no overflow path.
    let key = ((person_id as u64) << 32) | (date.num_days_from_ce() as u64);
    !(key as i64)
}

/// The occurrence as the event reads report it: the synthetic id, the local
/// feed's sentinel 0 (no feed row is ever written for a computed thing), a
/// uid the notifier can arm and cancel by, and the person's own summary shape.
pub fn event_for(person: &Person, date: NaiveDate) -> CalendarEvent {
    CalendarEvent {
        id: event_id(person.id, date),
        feed_id: 0,
        uid: format!("rec-{}-{}", person.id, fmt_date(date)),
        person_id: Some(person.id),
        summary: format!("1:1 with {}", person.name),
        attendees: Vec::new(),
        start_at: compose(date, person.series_time.as_deref()),
        end_at: None,
        kind: crate::domain::EventKind::Recurring,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Timelike;

    fn person(
        cadence: Cadence,
        anchor: Option<NaiveDate>,
        created: NaiveDate,
    ) -> Person {
        // The created day is the effective start when no anchor is stored, so
        // the helper must honour it or the fallback test tests nothing.
        let t = created.and_hms_opt(0, 0, 0).unwrap().and_utc();
        Person {
            id: 1,
            name: "Ada".into(),
            email: None,
            team: None,
            cadence,
            cadence_anchor: anchor,
            series_time: None,
            color_seed: 0,
            notes: String::new(),
            is_archived: false,
            created_at: t,
            updated_at: t,
        }
    }

    fn d(y: i32, m: u32, day: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(y, m, day).unwrap()
    }

    #[test]
    fn weekly_biweekly_monthly_sequences() {
        // Weekly: seven-day steps from the anchor.
        let p = person(Cadence::Weekly, Some(d(2026, 7, 9)), d(2026, 7, 9));
        let got = dates_in_window(&p, &[], d(2026, 7, 9), d(2026, 8, 31));
        assert_eq!(
            got,
            vec![
                d(2026, 7, 9),
                d(2026, 7, 16),
                d(2026, 7, 23),
                d(2026, 7, 30),
                d(2026, 8, 6),
                d(2026, 8, 13),
                d(2026, 8, 20),
                d(2026, 8, 27),
            ]
        );

        // Biweekly: fourteen.
        let p = person(Cadence::Biweekly, Some(d(2026, 7, 9)), d(2026, 7, 9));
        let got = dates_in_window(&p, &[], d(2026, 7, 9), d(2026, 7, 31));
        assert_eq!(got, vec![d(2026, 7, 9), d(2026, 7, 23)]);

        // Monthly from the 31st: the day clamps to each month's length —
        // February 2026 has 28, and March takes the 31st back.
        let p = person(Cadence::Monthly, Some(d(2026, 1, 31)), d(2026, 1, 31));
        let got = dates_in_window(&p, &[], d(2026, 1, 31), d(2026, 4, 30));
        assert_eq!(
            got,
            vec![d(2026, 1, 31), d(2026, 2, 28), d(2026, 3, 31), d(2026, 4, 30)]
        );
    }

    #[test]
    fn null_anchor_falls_back_to_creation_day() {
        // A pre-anchor person: the series already meant to start when the
        // person did, and generation says so without a stored day.
        let p = person(Cadence::Weekly, None, d(2026, 5, 10));
        let got = dates_in_window(&p, &[], d(2026, 5, 1), d(2026, 5, 31));
        assert_eq!(
            got,
            vec![d(2026, 5, 10), d(2026, 5, 17), d(2026, 5, 24), d(2026, 5, 31)]
        );
    }

    #[test]
    fn skipped_dates_are_not_generated() {
        let p = person(Cadence::Weekly, Some(d(2026, 7, 9)), d(2026, 7, 9));
        let skipped = vec![d(2026, 7, 16)];
        let got = dates_in_window(&p, &skipped, d(2026, 7, 9), d(2026, 7, 30));
        assert_eq!(got, vec![d(2026, 7, 9), d(2026, 7, 23), d(2026, 7, 30)]);

        // No cadence and no series: archived or not, the generation is empty.
        let p = person(Cadence::None, Some(d(2026, 7, 9)), d(2026, 7, 9));
        assert!(dates_in_window(&p, &[], d(2026, 7, 1), d(2026, 12, 31)).is_empty());
    }

    #[test]
    fn occurrence_window_edges() {
        // The half-open month grid's local day range, [first, last]: the
        // anchor on the first day draws, the next occurrence on the day after
        // the last cell does not.
        let p = person(Cadence::Weekly, Some(d(2027, 6, 1)), d(2027, 6, 1));
        let got = dates_in_window(&p, &[], d(2027, 6, 1), d(2027, 6, 7));
        assert_eq!(got, vec![d(2027, 6, 1)]);
    }

    #[test]
    fn occurrence_instant_uses_local_wall_time() {
        let at = compose(d(2026, 7, 9), Some("09:00"));
        let local = at.with_timezone(&Local);
        assert_eq!(local.date_naive(), d(2026, 7, 9));
        assert_eq!(local.hour(), 9);
        assert_eq!(local.minute(), 0);
    }

    #[test]
    fn a_null_series_time_composes_at_the_default() {
        let at = compose(d(2026, 7, 9), None);
        let local = at.with_timezone(&Local);
        assert_eq!(local.date_naive(), d(2026, 7, 9));
        assert_eq!(local.hour(), 9);
    }

    #[test]
    fn a_malformed_series_time_reads_as_absent_and_composes_at_the_default() {
        // The writers validate, but a store document edited by hand never went
        // through them: a bad hour reads as absent, not a panic on a read.
        for bad in ["9:00", "25:00", "09:70", "ab:cd", "", "0900", "09:00:00"] {
            let at = compose(d(2026, 7, 9), Some(bad));
            let local = at.with_timezone(&Local);
            assert_eq!(local.date_naive(), d(2026, 7, 9), "{bad:?}");
            assert_eq!(local.hour(), 9, "{bad:?}");
        }
    }

    #[test]
    fn a_dst_gap_wall_time_falls_back_instead_of_panicking() {
        // 2026-03-08 02:30 does not exist in America/New_York — the clocks
        // jump 02:00 → 03:00 — and the old `compose` panicked there, taking
        // every read of the series down with it. Pinned against a fixed zone
        // so the test does not depend on the machine's own zone.
        let tz: chrono_tz::Tz = "America/New_York".parse().unwrap();
        let at = compose_in_zone(tz, d(2026, 3, 8), 2, 30);
        // The day's noon offset is EDT (UTC-4), so the wall time is read at
        // 06:30 UTC — one hour off on the gap day, but it rings.
        assert_eq!(
            at,
            DateTime::parse_from_rfc3339("2026-03-08T06:30:00Z").unwrap()
        );
        // A normal day still composes to the wall time itself (EDT, UTC-4).
        let ok = compose_in_zone(tz, d(2026, 3, 9), 2, 30);
        assert_eq!(
            ok,
            DateTime::parse_from_rfc3339("2026-03-09T06:30:00Z").unwrap()
        );
        // The ambiguous fallback day composes at its earliest, as before.
        let fall = compose_in_zone(tz, d(2026, 11, 1), 1, 30);
        assert_eq!(
            fall,
            DateTime::parse_from_rfc3339("2026-11-01T05:30:00Z").unwrap()
        );
    }

    #[test]
    fn synthetic_ids_are_stable_negative_and_injective() {
        let a = d(2026, 7, 9);
        let b = d(2026, 7, 16);
        assert!(event_id(1, a) < 0);
        assert_ne!(event_id(1, a), event_id(2, a));
        assert_ne!(event_id(1, a), event_id(1, b));
        assert_eq!(event_id(1, a), event_id(1, a));
    }

    #[test]
    fn next_after_walks_the_raw_series() {
        let p = person(Cadence::Weekly, Some(d(2026, 7, 9)), d(2026, 7, 9));
        assert_eq!(next_after(&p, d(2026, 7, 9)), Some(d(2026, 7, 16)));
        assert_eq!(next_after(&p, d(2026, 7, 10)), Some(d(2026, 7, 16)));
        // Monthly clamps on the way too.
        let m = person(Cadence::Monthly, Some(d(2026, 1, 31)), d(2026, 1, 31));
        assert_eq!(next_after(&m, d(2026, 1, 31)), Some(d(2026, 2, 28)));
    }
}
