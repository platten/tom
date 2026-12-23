//! Minimal RFC 5545 (ICS) parser: VEVENT blocks → `ParsedEvent`s.
//!
//! Supported: line unfolding (§3.1), `UID`, `SUMMARY` (with `\,` `\;` `\\`
//! `\N` unescaping), `ATTENDEE` (mailto prefix stripped, lower-cased), and
//! `DTSTART`/`DTEND` in UTC, `TZID`-local, or `VALUE=DATE` forms. A
//! date-time with neither `Z` nor `TZID` (floating) is read as UTC.
//!
//! Deliberately unsupported: recurrence — `RRULE` is ignored, so a recurring
//! event contributes only its literal (exemplary) instance. TOM's "when
//! should I meet them" answer comes from cadence logic, not the calendar,
//! and URL subscriptions typically serve *expanded* instances anyway.
//! Expansion is future work if un-expanded feeds turn up.

use chrono::{DateTime, NaiveDate, NaiveDateTime, NaiveTime, TimeZone, Utc};
use chrono_tz::Tz;

use crate::domain::{ParsedEvent, fmt_dt, parse_dt};
use crate::error::{Result, TomError};

const DT_LOCAL_FMT: &str = "%Y%m%dT%H%M%S";
const DATE_ONLY_FMT: &str = "%Y%m%d";

/// Caps on untrusted ICS input. A feed is a document from somewhere else, so
/// its size bounds the work parsing it may do: the byte cap bounds the whole
/// document, the line cap bounds the unfolded structure built from it, the
/// event and attendee caps bound what a document may ask the database to
/// hold (the storage quotas in `repository::calendar` are the second line;
/// these stop a single feed from spending them in one pass). Oversized input
/// takes the same error path as a malformed feed — the feed fails loudly.
const MAX_ICS_BYTES: usize = 10 * 1024 * 1024;
const MAX_ICS_LINES: usize = 200_000;
const MAX_ICS_EVENTS: usize = 20_000;
const MAX_ICS_ATTENDEES: usize = 100;

fn cal_err(msg: impl Into<String>) -> TomError {
    TomError::Calendar(msg.into())
}

/// RFC 5545 §3.1: a folded line continues the previous one; unfolding drops
/// the newline and exactly one leading whitespace character.
fn unfold(raw: &str) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for chunk in raw.split('\n') {
        let line = chunk.strip_suffix('\r').unwrap_or(chunk);
        if let Some(rest) = line.strip_prefix([' ', '\t'])
            && let Some(prev) = lines.last_mut()
        {
            prev.push_str(rest);
            continue;
        }
        lines.push(line.to_string());
    }
    lines
}

struct ContentLine<'a> {
    name: &'a str,
    params: Vec<(&'a str, &'a str)>,
    value: &'a str,
}

/// Split `NAME;PARAM=v;PARAM2="q:u":value`. The value runs to end of line,
/// so colons inside it (URLs, `1:1`) survive untouched.
fn split_content_line(line: &str) -> Result<ContentLine<'_>> {
    let mut quoted = false;
    let mut colon = None;
    for (i, &b) in line.as_bytes().iter().enumerate() {
        match b {
            b'"' => quoted = !quoted,
            b':' if !quoted => {
                colon = Some(i);
                break;
            }
            _ => {}
        }
    }
    let Some(i) = colon else {
        return Err(cal_err(format!("content line without ':': {line:?}")));
    };
    let mut head = line[..i].split(';');
    let name = head.next().unwrap_or_default();
    let params = head.filter_map(|p| p.split_once('=')).collect();
    Ok(ContentLine {
        name,
        params,
        value: &line[i + 1..],
    })
}

/// Unescape ICS TEXT values: `\\` `\,` `\;` and `\N`/`\n` (newline).
/// Unknown escapes keep both characters — never lose feed content.
fn unescape_text(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some(c2 @ (',' | ';' | '\\')) => out.push(c2),
            Some('n') | Some('N') => out.push('\n'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => out.push('\\'),
        }
    }
    out
}

/// `mailto:jane@example.com` → `jane@example.com`; plain names kept as-is,
/// trimmed and lower-cased (matching what person matching compares against).
fn normalize_attendee(value: &str) -> String {
    let value = value.trim();
    // `mailto:` is seven ASCII bytes, so a match guarantees byte 7 is a char
    // boundary and `&value[7..]` is safe; `get(..7)` rather than `&value[..7]`
    // is what makes a *non*-matching attendee whose multibyte character lands
    // on byte 7 answer "no prefix" instead of panicking mid-slice.
    let core = match value.get(..7) {
        Some(head) if head.eq_ignore_ascii_case("mailto:") => &value[7..],
        _ => value,
    };
    core.trim().to_lowercase()
}

/// A UTC from `20261109T143000Z`, a TZID-local from
/// `DTSTART;TZID=America/New_York:20261109T093000`, or midnight UTC from
/// `DTSTART;VALUE=DATE:20261109`.
fn parse_ical_dt(what: &str, value: &str, params: &[(&str, &str)]) -> Result<DateTime<Utc>> {
    let value = value.trim();
    let param = |key: &str| {
        params
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(key))
            .map(|(_, v)| *v)
    };

    let dt = if param("VALUE").is_some_and(|v| v.eq_ignore_ascii_case("DATE")) {
        let date = NaiveDate::parse_from_str(value, DATE_ONLY_FMT)
            .map_err(|e| cal_err(format!("{what}: bad DATE value {value:?} ({e})")))?;
        date.and_time(NaiveTime::MIN).and_utc()
    } else if let Some(tzname) = param("TZID") {
        let tz: Tz = tzname
            .parse()
            .map_err(|_| cal_err(format!("{what}: unknown TZID {tzname:?}")))?;
        let naive = NaiveDateTime::parse_from_str(value, DT_LOCAL_FMT)
            .map_err(|e| cal_err(format!("{what}: bad local date-time {value:?} ({e})")))?;
        tz.from_local_datetime(&naive)
            .earliest()
            .map(|dt| dt.with_timezone(&Utc))
            .ok_or_else(|| cal_err(format!("{what}: {tzname} has no local time {value:?}")))?
    } else if let Some(stripped) = value.strip_suffix(['z', 'Z']) {
        // UTC form: strip the Z designator and attach UTC ourselves — chrono's
        // DateTime::parse_from_str chokes on the compact RFC 5545 digit run.
        let naive = NaiveDateTime::parse_from_str(stripped, DT_LOCAL_FMT).map_err(|e| {
            cal_err(format!("{what}: bad UTC date-time {value:?} ({e})"))
        })?;
        naive.and_utc()
    } else {
        // Floating time: the feed names no zone; read it as UTC.
        let naive = NaiveDateTime::parse_from_str(value, DT_LOCAL_FMT)
            .map_err(|e| cal_err(format!("{what}: bad date-time {value:?} ({e})")))?;
        naive.and_utc()
    };

    // The storage codec is `fmt_dt`/`parse_dt` — RFC 3339 with a four-digit
    // year. A feed timestamp outside that shape (a five-digit year, say)
    // parses here yet cannot round-trip through the store, and every later
    // read of the row it landed in would fail on the way back out. Refuse at
    // the door, before any write: the feed is rejected whole, not half-stored.
    let stored = fmt_dt(dt);
    match parse_dt(&stored) {
        Ok(back) if back == dt => Ok(dt),
        _ => Err(cal_err(format!(
            "{what}: {value:?} names a moment outside the years this database can store"
        ))),
    }
}

#[derive(Default)]
struct Partial {
    uid: Option<String>,
    summary: String,
    attendees: Vec<String>,
    start: Option<DateTime<Utc>>,
    end: Option<DateTime<Utc>>,
}

impl Partial {
    fn finish(self) -> Result<ParsedEvent> {
        let uid = self.uid.ok_or_else(|| cal_err("VEVENT without UID"))?;
        let start_at = self
            .start
            .ok_or_else(|| cal_err(format!("VEVENT {uid:?} without DTSTART")))?;
        Ok(ParsedEvent {
            uid,
            summary: self.summary,
            attendees: self.attendees,
            start_at,
            end_at: self.end,
        })
    }
}

/// Parse an ICS document into events, sorted by start (ties by uid).
/// Malformed VEVENTs (missing UID/DTSTART, unknown TZID) are hard errors so
/// a broken feed fails loudly instead of silently dropping meetings.
pub fn parse_ics(raw: &str) -> Result<Vec<ParsedEvent>> {
    // The size caps are checked before anything is built from the input:
    // unfolding and parsing are both bounded by the caps below.
    if raw.len() > MAX_ICS_BYTES {
        return Err(cal_err(format!(
            "calendar feed is too large to parse (over {MAX_ICS_BYTES} bytes)"
        )));
    }
    if raw.matches('\n').count() + 1 > MAX_ICS_LINES {
        return Err(cal_err(format!(
            "calendar feed has too many lines (over {MAX_ICS_LINES})"
        )));
    }

    let mut events: Vec<ParsedEvent> = Vec::new();
    let mut partial: Option<Partial> = None;
    let mut nested = 0usize; // components inside VEVENT (e.g. VALARM)

    for line in unfold(raw) {
        let Ok(cl) = split_content_line(&line) else {
            if partial.is_some() {
                return Err(cal_err(format!("bad content line inside VEVENT: {line:?}")));
            }
            continue; // junk between components: skip
        };
        let name = cl.name.to_ascii_uppercase();
        let kind = cl.value.to_ascii_uppercase();
        match name.as_str() {
            "BEGIN" if kind == "VEVENT" && partial.is_none() => partial = Some(Partial::default()),
            "BEGIN" if partial.is_some() => nested += 1,
            "END" if kind == "VEVENT" && nested == 0 => {
                if let Some(p) = partial.take() {
                    if events.len() >= MAX_ICS_EVENTS {
                        return Err(cal_err(format!(
                            "calendar feed has too many events (over {MAX_ICS_EVENTS})"
                        )));
                    }
                    events.push(p.finish()?);
                }
            }
            "END" if partial.is_some() && nested > 0 => nested -= 1,
            "UID" | "SUMMARY" | "ATTENDEE" | "DTSTART" | "DTEND" if nested == 0 => {
                let Some(p) = partial.as_mut() else { continue }; // stray prop outside any VEVENT
                match name.as_str() {
                    "UID" => p.uid = Some(cl.value.to_string()),
                    "SUMMARY" => p.summary = unescape_text(cl.value),
                    "ATTENDEE" => {
                        if p.attendees.len() >= MAX_ICS_ATTENDEES {
                            return Err(cal_err(format!(
                                "calendar event has too many attendees (over {MAX_ICS_ATTENDEES})"
                            )));
                        }
                        p.attendees.push(normalize_attendee(cl.value));
                    }
                    "DTSTART" => p.start = Some(parse_ical_dt("DTSTART", cl.value, &cl.params)?),
                    "DTEND" => p.end = Some(parse_ical_dt("DTEND", cl.value, &cl.params)?),
                    _ => {}
                }
            }
            _ => {} // VERSION, PRODID, DESCRIPTION, RRULE, …: not consumed
        }
    }

    events.sort_by(|a, b| a.start_at.cmp(&b.start_at).then(a.uid.cmp(&b.uid)));
    Ok(events)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::parse_dt;

    fn ics(lines: Vec<String>) -> String {
        lines.join("\r\n")
    }

    fn wrap(event_lines: &[&str]) -> Vec<String> {
        let mut all = vec!["BEGIN:VCALENDAR".to_string(), "VERSION:2.0".to_string()];
        all.extend(event_lines.iter().map(|s| s.to_string()));
        all.push("END:VCALENDAR".to_string());
        all
    }

    #[test]
    fn basic_utc_event() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:1@example",
            "SUMMARY:1:1 with Ada",
            "DTSTART:20261109T143000Z",
            "DTEND:20261109T150000Z",
            "ATTENDEE;CN=Ada Lovelace:mailto:ADA@Example.COM",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events.len(), 1);
        let e = &events[0];
        assert_eq!(e.uid, "1@example");
        assert_eq!(e.summary, "1:1 with Ada"); // colon inside the value survives
        assert_eq!(e.start_at, parse_dt("2026-11-09T14:30:00Z").unwrap());
        assert_eq!(e.end_at, Some(parse_dt("2026-11-09T15:00:00Z").unwrap()));
        assert_eq!(e.attendees, vec!["ada@example.com".to_string()]);
    }

    #[test]
    fn non_ascii_attendee_names_do_not_slice_mid_char() {
        // The old `&value[..7]` prefix check panicked when byte 7 of a
        // bare-name attendee landed inside a multibyte character — "Renéeą"
        // cuts mid-`ą`. A feed's ATTENDEE is untrusted input, and only the
        // bridge's `catch_unwind` was saving the call; `get(..7)` refuses the
        // prefix instead, and a real `mailto:` ahead of the accents still
        // strips.
        assert_eq!(normalize_attendee("  Renéeą@tom.test "), "renéeą@tom.test");
        assert_eq!(normalize_attendee("MAILTO:Renée@Example.COM"), "renée@example.com");
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:nonascii",
            "DTSTART:20261109T080000Z",
            "ATTENDEE:Renéeą@tom.test",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events[0].attendees, vec!["renéeą@tom.test".to_string()]);
    }

    #[test]
    fn folded_lines_unfold() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:u2",
            "DTSTART:20261110T090000Z",
            "SUMMARY:Quarterly review for the very long team name",
            "  that was folded",
            "END:VEVENT",
        ])))
        .unwrap();
        // One fold marker (the leading space) is removed; the rest stays verbatim.
        assert_eq!(events[0].summary, "Quarterly review for the very long team name that was folded");
    }

    #[test]
    fn tzid_local_times_shift_to_utc() {
        // 2026-11-09: New York is on EST (UTC−5); 2026-06-15: on EDT (UTC−4).
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:winter",
            "DTSTART;TZID=America/New_York:20261109T093000",
            "DTEND;TZID=America/New_York:20261109T100000",
            "END:VEVENT",
            "BEGIN:VEVENT",
            "UID:summer",
            "DTSTART;TZID=America/New_York:20260615T093000",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events.len(), 2);
        // Same 09:30 local, shifted by the offset each date actually has:
        // June on EDT (UTC−4) → 13:30Z, November on EST (UTC−5) → 14:30Z.
        assert_eq!(events[0].uid, "summer"); // June sorts before November
        assert_eq!(events[0].start_at, parse_dt("2026-06-15T13:30:00Z").unwrap());
        assert_eq!(events[1].uid, "winter");
        assert_eq!(events[1].start_at, parse_dt("2026-11-09T14:30:00Z").unwrap());
        assert_eq!(events[1].end_at, Some(parse_dt("2026-11-09T15:00:00Z").unwrap()));
    }

    #[test]
    fn date_only_value_becomes_midnight_utc() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:allday",
            "SUMMARY:Offsite",
            "DTSTART;VALUE=DATE:20261112",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events[0].start_at, parse_dt("2026-11-12T00:00:00Z").unwrap());
        assert_eq!(events[0].end_at, None);
    }

    #[test]
    fn floating_time_is_read_as_utc() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:float",
            "DTSTART:20261109T080000",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events[0].start_at, parse_dt("2026-11-09T08:00:00Z").unwrap());
    }

    #[test]
    fn text_escapes_unescape() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:esc",
            "DTSTART:20261109T080000Z",
            r"SUMMARY:Ads\, meetings\; notes\\ \Ndone",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events[0].summary, "Ads, meetings; notes\\ \ndone");
    }

    #[test]
    fn lowercase_property_names_work() {
        let events = parse_ics(&ics(wrap(&[
            "begin:vevent",
            "uid:u9",
            "dtstart:20261109T080000Z",
            "end:vevent",
        ])))
        .unwrap();
        assert_eq!(events[0].uid, "u9");
    }

    #[test]
    fn valarm_summary_does_not_overwrite_event() {
        let events = parse_ics(&ics(wrap(&[
            "BEGIN:VEVENT",
            "UID:nested",
            "SUMMARY:Real 1:1",
            "DTSTART:20261109T080000Z",
            "BEGIN:VALARM",
            "ACTION:DISPLAY",
            "SUMMARY:Alarm!",
            "TRIGGER:-PT15M",
            "END:VALARM",
            "END:VEVENT",
        ])))
        .unwrap();
        assert_eq!(events[0].summary, "Real 1:1");
    }

    #[test]
    fn malformed_events_are_hard_errors() {
        let missing_uid = wrap(&["BEGIN:VEVENT", "DTSTART:20261109T080000Z", "END:VEVENT"]);
        assert!(matches!(
            parse_ics(&ics(missing_uid)),
            Err(TomError::Calendar(_))
        ));
        let missing_start = wrap(&["BEGIN:VEVENT", "UID:u", "END:VEVENT"]);
        assert!(matches!(
            parse_ics(&ics(missing_start)),
            Err(TomError::Calendar(_))
        ));
        let bad_tz = wrap(&[
            "BEGIN:VEVENT",
            "UID:u",
            "DTSTART;TZID=Mars/Olympus_Mons:20261109T080000",
            "END:VEVENT",
        ]);
        assert!(matches!(
            parse_ics(&ics(bad_tz)),
            Err(TomError::Calendar(_))
        ));
    }

    #[test]
    fn empty_feed_is_zero_events() {
        assert!(parse_ics(&ics(wrap(&[]))).unwrap().is_empty());
        assert!(parse_ics("").unwrap().is_empty());
    }

    #[test]
    fn timestamps_outside_the_storable_year_range_are_refused() {
        // The storage codec is RFC 3339 with a four-digit year; a five-digit
        // year parses here yet could never round-trip through the store, and
        // the row it landed in would fail every later read. The feed is
        // refused whole, before any write.
        let too_far = wrap(&[
            "BEGIN:VEVENT",
            "UID:far",
            "DTSTART:100000101T000000Z",
            "END:VEVENT",
        ]);
        assert!(matches!(
            parse_ics(&ics(too_far)),
            Err(TomError::Calendar(_))
        ));
        // A date-only value outside the range refuses the same way.
        let date_only = wrap(&[
            "BEGIN:VEVENT",
            "UID:fardate",
            "DTSTART;VALUE=DATE:100000101",
            "END:VEVENT",
        ]);
        assert!(matches!(
            parse_ics(&ics(date_only)),
            Err(TomError::Calendar(_))
        ));
        // The four-digit edge still lands: 9999 is storable, so it parses.
        let edge = wrap(&[
            "BEGIN:VEVENT",
            "UID:edge",
            "DTSTART:99991231T235959Z",
            "END:VEVENT",
        ]);
        assert!(parse_ics(&ics(edge)).is_ok());
    }

    #[test]
    fn oversized_feeds_take_the_error_path() {
        // Bytes: the cap is checked before anything is built from the input.
        let huge = "A".repeat(MAX_ICS_BYTES + 1);
        assert!(matches!(parse_ics(&huge), Err(TomError::Calendar(_))));

        // Lines.
        let many_lines = vec!["X".to_string(); MAX_ICS_LINES + 1].join("\r\n");
        assert!(matches!(parse_ics(&many_lines), Err(TomError::Calendar(_))));

        // Events: one more than the cap, each a complete minimal VEVENT.
        let mut lines = vec!["BEGIN:VCALENDAR".to_string()];
        for i in 0..=MAX_ICS_EVENTS {
            lines.push(format!("BEGIN:VEVENT\r\nUID:u{i}\r\nDTSTART:20261109T080000Z\r\nEND:VEVENT"));
        }
        lines.push("END:VCALENDAR".to_string());
        assert!(matches!(parse_ics(&lines.join("\n")), Err(TomError::Calendar(_))));

        // Attendees: one more than the cap on a single event.
        let mut event = vec![
            "BEGIN:VEVENT".to_string(),
            "UID:many".to_string(),
            "DTSTART:20261109T080000Z".to_string(),
        ];
        for i in 0..=MAX_ICS_ATTENDEES {
            event.push(format!("ATTENDEE:mailto:p{i}@example.com"));
        }
        event.push("END:VEVENT".to_string());
        let event_refs: Vec<&str> = event.iter().map(String::as_str).collect();
        let all = ics(wrap(&event_refs));
        assert!(matches!(parse_ics(&all), Err(TomError::Calendar(_))));
    }
}
