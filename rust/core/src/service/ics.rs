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

use crate::domain::ParsedEvent;
use crate::error::{Result, TomError};

const DT_LOCAL_FMT: &str = "%Y%m%dT%H%M%S";
const DATE_ONLY_FMT: &str = "%Y%m%d";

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

    if param("VALUE").is_some_and(|v| v.eq_ignore_ascii_case("DATE")) {
        let date = NaiveDate::parse_from_str(value, DATE_ONLY_FMT)
            .map_err(|e| cal_err(format!("{what}: bad DATE value {value:?} ({e})")))?;
        return Ok(date.and_time(NaiveTime::MIN).and_utc());
    }
    if let Some(tzname) = param("TZID") {
        let tz: Tz = tzname
            .parse()
            .map_err(|_| cal_err(format!("{what}: unknown TZID {tzname:?}")))?;
        let naive = NaiveDateTime::parse_from_str(value, DT_LOCAL_FMT)
            .map_err(|e| cal_err(format!("{what}: bad local date-time {value:?} ({e})")))?;
        return tz
            .from_local_datetime(&naive)
            .earliest()
            .map(|dt| dt.with_timezone(&Utc))
            .ok_or_else(|| cal_err(format!("{what}: {tzname} has no local time {value:?}")));
    }
    // UTC form: strip the Z designator and attach UTC ourselves — chrono's
    // DateTime::parse_from_str chokes on the compact RFC 5545 digit run.
    if let Some(stripped) = value.strip_suffix(['z', 'Z']) {
        let naive = NaiveDateTime::parse_from_str(stripped, DT_LOCAL_FMT).map_err(|e| {
            cal_err(format!("{what}: bad UTC date-time {value:?} ({e})"))
        })?;
        return Ok(naive.and_utc());
    }
    // Floating time: the feed names no zone; read it as UTC.
    let naive = NaiveDateTime::parse_from_str(value, DT_LOCAL_FMT)
        .map_err(|e| cal_err(format!("{what}: bad date-time {value:?} ({e})")))?;
    Ok(naive.and_utc())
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
                    events.push(p.finish()?);
                }
            }
            "END" if partial.is_some() && nested > 0 => nested -= 1,
            "UID" | "SUMMARY" | "ATTENDEE" | "DTSTART" | "DTEND" if nested == 0 => {
                let Some(p) = partial.as_mut() else { continue }; // stray prop outside any VEVENT
                match name.as_str() {
                    "UID" => p.uid = Some(cl.value.to_string()),
                    "SUMMARY" => p.summary = unescape_text(cl.value),
                    "ATTENDEE" => p.attendees.push(normalize_attendee(cl.value)),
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
}
