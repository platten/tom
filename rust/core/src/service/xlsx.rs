//! The Excel export of the saved 1:1s.
//!
//! One sheet per person who has at least one saved 1:1 (alphabetical by the
//! sanitized sheet name, archived included — the backup's "everything saved"
//! rule), one row per 1:1, oldest first, in the local zone the caller names.
//! The platform's UI layer has no xlsx writer, so the workbook is built here
//! in the core and the bytes cross the bridge base64-encoded.

use chrono_tz::Tz;
use rust_xlsxwriter::{Format, Workbook};

use crate::domain::{Meeting, Person};
use crate::error::Result;
use crate::schema::Schema;

/// The columns every sheet has before the note fields: the 1:1's own facts.
const FIXED_HEADERS: [&str; 5] = [
    "Date",
    "Time",
    "Summary",
    "Duration (min)",
    "Channel",
];

/// The note columns, as `(header, field key)` pairs: one per schema field,
/// in schema order, then one per key the meetings' frozen snapshots carry
/// that the schema does not know — the union, so no recorded value is ever
/// dropped from the sheet. A schema key is headed by the schema's label; an
/// extra key by the frozen label of the first meeting (oldest first) that
/// carries it, because that is the only label that key ever had.
fn field_columns(schema: &Schema, meetings: &[Meeting]) -> Vec<(String, String)> {
    let mut cols: Vec<(String, String)> = schema
        .fields
        .iter()
        .map(|f| (f.label.clone(), f.key.clone()))
        .collect();
    let mut seen: std::collections::HashSet<String> =
        schema.fields.iter().map(|f| f.key.clone()).collect();
    // First-seen order follows the rows' own order: oldest meeting first.
    let mut ordered: Vec<&Meeting> = meetings.iter().collect();
    ordered.sort_by(|a, b| a.occurred_at.cmp(&b.occurred_at).then(a.id.cmp(&b.id)));
    for m in ordered {
        for f in &m.fields {
            if seen.insert(f.key.clone()) {
                cols.push((f.label.clone(), f.key.clone()));
            }
        }
    }
    cols
}

/// A person's name as a sheet name: Excel allows no `[]:*?/\`, caps the name
/// at 31 characters, and will not take a name that reads empty.
fn sanitize_sheet_name(name: &str) -> String {
    let replaced: String = name
        .chars()
        .map(|c| if matches!(c, '[' | ']' | ':' | '*' | '?' | '/' | '\\') { ' ' } else { c })
        .collect();
    let trimmed = replaced.trim();
    let cut: String = trimmed.chars().take(31).collect();
    if cut.is_empty() {
        "Untitled".into()
    } else {
        cut
    }
}

/// The first name not yet taken: Excel sheet names are unique
/// case-insensitively, so the second "A" becomes "A 2", "A 3", …. The
/// candidate is truncated *around* the suffix, not after it: with a base at
/// the 31-character cap, a truncate-after-suffix would eat the suffix and
/// every `n` would name the same string — a de-duplication that never ends
/// (and the export runs on the app's main thread, so "never" means "the app
/// is not responding"). Reserving the suffix's space keeps every candidate
/// distinct for every `n`, which is what makes the loop terminate.
fn unique_name(base: &str, used: &mut std::collections::HashSet<String>) -> String {
    if used.insert(base.to_lowercase()) {
        return base.to_string();
    }
    let mut n = 2u32;
    loop {
        let suffix = format!(" {n}");
        let budget = 31usize.saturating_sub(suffix.len());
        let candidate: String =
            format!("{}{}", base.chars().take(budget).collect::<String>(), suffix);
        if used.insert(candidate.to_lowercase()) {
            return candidate;
        }
        n += 1;
    }
}

/// The workbook's bytes: sheets in order, header row bold, then the rows.
pub(crate) fn build_workbook(
    people: &[Person],
    meetings: &[Meeting],
    tz: &Tz,
    schema: &Schema,
) -> Result<Vec<u8>> {
    let mut workbook = Workbook::new();
    let bold = Format::new().set_bold();
    let blank = Format::new();
    let cols = field_columns(schema, meetings);

    // Sheet order is the sanitized name's — what the user sees — with the
    // person's id breaking a tie the names cannot.
    let mut sheets: Vec<(&Person, String)> = people
        .iter()
        .filter(|p| meetings.iter().any(|m| m.person_id == p.id))
        .map(|p| (p, sanitize_sheet_name(&p.name)))
        .collect();
    sheets.sort_by(|a, b| {
        a.1.to_lowercase()
            .cmp(&b.1.to_lowercase())
            .then(a.0.id.cmp(&b.0.id))
    });

    let mut used = std::collections::HashSet::new();
    for (person, name) in sheets {
        let worksheet = workbook.add_worksheet().set_name(unique_name(&name, &mut used))?;
        for (col, header) in FIXED_HEADERS.iter().enumerate() {
            worksheet.write_with_format(0, col as u16, *header, &bold)?;
        }
        for (i, (header, _)) in cols.iter().enumerate() {
            worksheet.write_with_format(0, (FIXED_HEADERS.len() + i) as u16, header, &bold)?;
        }
        let mut rows: Vec<&Meeting> = meetings
            .iter()
            .filter(|m| m.person_id == person.id)
            .collect();
        rows.sort_by(|a, b| a.occurred_at.cmp(&b.occurred_at).then(a.id.cmp(&b.id)));
        for (i, m) in rows.iter().enumerate() {
            let row = (i + 1) as u32;
            // The stored instant in the caller's zone: the day and hour a
            // human reading the sheet expects, which a near-midnight meeting
            // can put on the next local day.
            let local = m.occurred_at.with_timezone(tz);
            worksheet.write_string(row, 0, &local.format("%Y-%m-%d").to_string())?;
            worksheet.write_string(row, 1, &local.format("%H:%M").to_string())?;
            worksheet.write_string(row, 2, &m.summary)?;
            match m.duration_min {
                Some(d) => worksheet.write_number(row, 3, d as f64)?,
                None => worksheet.write_blank(row, 3, &blank)?,
            };
            match &m.channel {
                Some(c) => worksheet.write_string(row, 4, c)?,
                None => worksheet.write_blank(row, 4, &blank)?,
            };
            for (i, (_, key)) in cols.iter().enumerate() {
                let col = (FIXED_HEADERS.len() + i) as u16;
                // The column is the union's, the row is the meeting's: a
                // field the meeting never recorded writes a blank cell.
                let value = m
                    .fields
                    .iter()
                    .find(|f| f.key == *key)
                    .map(|f| f.value.as_str())
                    .unwrap_or("");
                worksheet.write_string(row, col, value)?;
            }
        }
    }
    Ok(workbook.save_to_buffer()?)
}

#[cfg(test)]
mod tests {
    use crate::domain::{Cadence, MeetingField, parse_dt};
    use crate::repository::meetings::MeetingDraft;
    use crate::repository::people::PersonDraft;
    use crate::service::Service;
    use calamine::{Data, Reader};
    use chrono::{NaiveDate, Utc};

    fn day(y: i32, m: u32, d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(y, m, d).unwrap()
    }

    fn person(svc: &Service, name: &str) -> i64 {
        svc.create_person(&PersonDraft {
            name: name.into(),
            email: None,
            team: None,
            cadence: Cadence::None,
            cadence_anchor: None,
            series_time: None,
            notes: String::new(),
        })
        .unwrap()
        .id
    }

    fn meeting(
        svc: &Service,
        person_id: i64,
        at: &str,
        duration: Option<i64>,
        channel: Option<&str>,
        summary: &str,
        notes: &str,
    ) {
        svc.create_meeting(&MeetingDraft {
            person_id,
            occurred_at: parse_dt(at).unwrap(),
            duration_min: duration,
            channel: channel.map(str::to_string),
            summary: summary.into(),
            fields: vec![
                MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: String::new() },
                MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: String::new() },
                MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: String::new() },
                MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: notes.into() },
            ],
            new_action_items: vec![],
        })
        .unwrap();
    }

    fn workbook(bytes: &[u8]) -> calamine::Xlsx<std::io::Cursor<&[u8]>> {
        calamine::Xlsx::new(std::io::Cursor::new(bytes)).unwrap()
    }

    fn sheet_names(bytes: &[u8]) -> Vec<String> {
        workbook(bytes).sheet_names().iter().cloned().collect()
    }

    /// A sheet's rows as strings: `Data::String` verbatim, an empty cell as
    /// `""`, a number as its plain text (`30`, not `30.0`).
    fn rows(bytes: &[u8], sheet: &str) -> Vec<Vec<String>> {
        let mut wb = workbook(bytes);
        let range = wb.worksheet_range(sheet).unwrap();
        range
            .rows()
            .map(|row| {
                row.iter()
                    .map(|c| match c {
                        Data::String(s) => s.clone(),
                        Data::Empty => String::new(),
                        Data::Int(n) => n.to_string(),
                        Data::Float(n) => format!("{n:.0}"),
                        other => other.to_string(),
                    })
                    .collect()
            })
            .collect()
    }

    #[test]
    fn workbook_carries_one_sheet_per_person_with_meetings() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        let bob = person(&svc, "Bob");
        person(&svc, "Carol"); // no meetings: no sheet
        meeting(&svc, ada, "2026-11-24T10:30:00Z", None, None, "Sync 2", "");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", Some(30), Some("Zoom"), "Weekly sync", "");
        meeting(
            &svc,
            bob,
            "2026-11-12T15:00:00Z",
            Some(45),
            Some("Meet"),
            "B sync",
            "",
        );

        let bytes = svc.export_meetings_xlsx("UTC", None, None).unwrap();
        assert_eq!(sheet_names(&bytes), vec!["Ada", "Bob"]);

        let ada_rows = rows(&bytes, "Ada");
        assert_eq!(
            ada_rows[0],
            vec![
                "Date", "Time", "Summary", "Duration (min)", "Channel", "Roses", "Thorns",
                "Help Needed", "Other Notes"
            ]
        );
        // Oldest first, whatever the insertion order was.
        assert_eq!(
            ada_rows[1],
            vec!["2026-11-10", "10:30", "Weekly sync", "30", "Zoom", "", "", "", ""]
        );
        // No declared duration or channel: the cells are empty, not zero.
        assert_eq!(
            ada_rows[2],
            vec!["2026-11-24", "10:30", "Sync 2", "", "", "", "", "", ""]
        );

        let bob_rows = rows(&bytes, "Bob");
        assert_eq!(
            bob_rows[1],
            vec!["2026-11-12", "15:00", "B sync", "45", "Meet", "", "", "", ""]
        );
    }

    #[test]
    fn sheet_names_sanitize_and_dedup() {
        let svc = Service::open_in_memory().unwrap();
        let long = "A".repeat(40);
        for name in ["Ada/Love?", "A", "a", &long, "[]"] {
            let id = person(&svc, name);
            meeting(&svc, id, "2026-11-10T10:30:00Z", None, None, "s", "");
        }

        let bytes = svc.export_meetings_xlsx("UTC", None, None).unwrap();
        let names = sheet_names(&bytes);
        let truncated: String = long.chars().take(31).collect();
        // Sorted case-insensitively by the sanitized name; "A" and "a" keep
        // their creation order inside the tie, the second suffixed with its
        // own name.
        assert_eq!(
            names,
            vec![
                "A".to_string(),
                "a 2".to_string(),
                truncated,
                "Ada Love".to_string(),
                "Untitled".to_string(),
            ]
        );
    }

    #[test]
    fn duplicate_long_names_get_distinct_sheets() {
        // Two people whose names sanitize to the same 31-character string:
        // the second's suffixed name must still fit the cap, so the suffix
        // keeps its own space instead of being truncated away (which made
        // every candidate identical and the de-duplication run forever).
        let svc = Service::open_in_memory().unwrap();
        let name = "B".repeat(31);
        for _ in 0..2 {
            let id = person(&svc, &name);
            meeting(&svc, id, "2026-11-10T10:30:00Z", None, None, "s", "");
        }
        let bytes = svc.export_meetings_xlsx("UTC", None, None).unwrap();
        assert_eq!(
            sheet_names(&bytes),
            vec![name.clone(), format!("{} 2", "B".repeat(29))]
        );
    }

    #[test]
    fn local_date_crosses_midnight() {
        let svc = Service::open_in_memory().unwrap();
        let id = person(&svc, "Ada");
        meeting(&svc, id, "2026-06-30T23:30:00Z", None, None, "s", "");

        // +14: the stored instant is the next local day, 13:30.
        let bytes = svc.export_meetings_xlsx("Pacific/Kiritimati", None, None).unwrap();
        let row = &rows(&bytes, "Ada")[1];
        assert_eq!(row[0], "2026-07-01");
        assert_eq!(row[1], "13:30");
    }

    #[test]
    fn notes_with_newlines_commas_and_quotes_land_whole() {
        let svc = Service::open_in_memory().unwrap();
        let id = person(&svc, "Ada");
        let notes = "Line 1, with \"quotes\"\nline 2";
        meeting(&svc, id, "2026-11-10T10:30:00Z", None, None, "s", notes);

        let bytes = svc.export_meetings_xlsx("UTC", None, None).unwrap();
        // Other Notes is the ninth column; the three new note columns stay
        // empty for a meeting that only ever wrote other notes.
        let row = &rows(&bytes, "Ada")[1];
        assert_eq!(row[8], notes);
        assert_eq!(&row[5..8], ["", "", ""]);
    }

    #[test]
    fn a_key_the_schema_does_not_know_gets_its_own_blank_filled_column() {
        // The union: a key the current schema does not know, but the
        // meetings' frozen snapshots do, still reaches the sheet — headed by
        // the frozen label the recording carried — and a meeting that does
        // not carry the key writes a blank cell in it.
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        let bob = person(&svc, "Bob");

        // Ada's meeting was recorded under a hand-edited schema: a "wins"
        // field the default schema has never heard of, with its own label.
        svc.create_meeting(&MeetingDraft {
            person_id: ada,
            occurred_at: parse_dt("2026-11-10T10:30:00Z").unwrap(),
            duration_min: None,
            channel: None,
            summary: "Ada sync".into(),
            fields: vec![
                MeetingField { key: "wins".into(), label: "Wins".into(), email: true, value: "shipped".into() },
                MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: "all good".into() },
            ],
            new_action_items: vec![],
        })
        .unwrap();
        // Bob's meeting carries the default fields, none of them "wins".
        meeting(&svc, bob, "2026-11-12T15:00:00Z", None, None, "B sync", "hi");

        let bytes = svc.export_meetings_xlsx("UTC", None, None).unwrap();
        // Schema order first, then the unknown key's own column.
        assert_eq!(
            rows(&bytes, "Ada")[0],
            vec![
                "Date", "Time", "Summary", "Duration (min)", "Channel", "Roses", "Thorns",
                "Help Needed", "Other Notes", "Wins"
            ]
        );
        // Ada's values land under their own columns — and under the default
        // four her meeting never recorded, the cells are blank.
        assert_eq!(
            rows(&bytes, "Ada")[1],
            vec!["2026-11-10", "10:30", "Ada sync", "", "", "", "", "", "all good", "shipped"]
        );
        // Bob's meeting has no "wins" field: its cell in that column is
        // blank, and no value spills into a neighbouring column.
        assert_eq!(
            rows(&bytes, "Bob")[1],
            vec!["2026-11-12", "15:00", "B sync", "", "", "", "", "", "hi", ""]
        );
    }

    #[test]
    fn empty_database_refuses_with_the_users_sentence() {
        let svc = Service::open_in_memory().unwrap();
        let err = svc.export_meetings_xlsx("UTC", None, None).unwrap_err();
        assert_eq!(err.to_string(), "No 1:1s to export yet");
    }

    #[test]
    fn unknown_timezone_is_refused() {
        let svc = Service::open_in_memory().unwrap();
        let err = svc.export_meetings_xlsx("Not/AZone", None, None).unwrap_err();
        assert!(
            err.to_string().starts_with("Unknown timezone:"),
            "got {:?}",
            err.to_string()
        );
    }

    #[test]
    fn range_keeps_meetings_whose_local_date_falls_inside() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "first", "");
        meeting(&svc, ada, "2026-11-24T10:30:00Z", None, None, "second", "");

        // An inside range keeps only the row it covers.
        let bytes = svc
            .export_meetings_xlsx("UTC", Some(day(2026, 11, 12)), Some(day(2026, 11, 30)))
            .unwrap();
        let ada_rows = rows(&bytes, "Ada");
        assert_eq!(ada_rows.len(), 2); // the header plus one row
        assert_eq!(ada_rows[1][0], "2026-11-24");

        // Both ends inclusive: the boundary days are the meetings' own days.
        let bytes = svc
            .export_meetings_xlsx("UTC", Some(day(2026, 11, 10)), Some(day(2026, 11, 24)))
            .unwrap();
        let ada_rows = rows(&bytes, "Ada");
        assert_eq!(ada_rows.len(), 3);
        assert_eq!(ada_rows[1][0], "2026-11-10");
        assert_eq!(ada_rows[2][0], "2026-11-24");
    }

    #[test]
    fn range_compares_local_days_not_stored_utc() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        // 23:30 UTC is 13:30 the next local day at +14 — the sheet prints
        // 2026-07-01, and that is the day the range compares against.
        meeting(&svc, ada, "2026-06-30T23:30:00Z", None, None, "s", "");

        let bytes = svc
            .export_meetings_xlsx(
                "Pacific/Kiritimati",
                Some(day(2026, 7, 1)),
                Some(day(2026, 7, 1)),
            )
            .unwrap();
        assert_eq!(rows(&bytes, "Ada")[1][0], "2026-07-01");

        // The stored UTC day is not what the range compares against.
        let err = svc
            .export_meetings_xlsx(
                "Pacific/Kiritimati",
                Some(day(2026, 6, 30)),
                Some(day(2026, 6, 30)),
            )
            .unwrap_err();
        assert_eq!(err.to_string(), "No 1:1s in the selected date range");
    }

    #[test]
    fn start_after_end_is_refused() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "s", "");
        let err = svc
            .export_meetings_xlsx("UTC", Some(day(2026, 6, 2)), Some(day(2026, 6, 1)))
            .unwrap_err();
        assert_eq!(err.to_string(), "The start date is after the end date");
    }

    #[test]
    fn future_dates_are_refused() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "s", "");

        let err = svc
            .export_meetings_xlsx("UTC", Some(day(2035, 1, 1)), None)
            .unwrap_err();
        assert_eq!(err.to_string(), "Dates cannot be in the future");
        let err = svc
            .export_meetings_xlsx("UTC", None, Some(day(2035, 1, 1)))
            .unwrap_err();
        assert_eq!(err.to_string(), "Dates cannot be in the future");

        // Today is allowed — a meeting today is not the future. (A midnight
        // crossing between test and core can only make the core's today
        // newer, which keeps today allowed — the test cannot flake.)
        let today = Utc::now().date_naive();
        meeting(
            &svc,
            ada,
            &format!("{}T10:30:00Z", today),
            None,
            None,
            "today",
            "",
        );
        svc.export_meetings_xlsx("UTC", Some(today), Some(today))
            .unwrap();
    }

    #[test]
    fn one_sided_range_is_open_at_the_missing_end() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "first", "");
        meeting(&svc, ada, "2026-11-24T10:30:00Z", None, None, "second", "");

        // From only: everything from 11-10 on — both rows.
        let bytes = svc
            .export_meetings_xlsx("UTC", Some(day(2026, 11, 10)), None)
            .unwrap();
        assert_eq!(rows(&bytes, "Ada").len(), 3);

        // To only: everything up to 11-10 — the first row only.
        let bytes = svc
            .export_meetings_xlsx("UTC", None, Some(day(2026, 11, 10)))
            .unwrap();
        let ada_rows = rows(&bytes, "Ada");
        assert_eq!(ada_rows.len(), 2);
        assert_eq!(ada_rows[1][0], "2026-11-10");
    }

    #[test]
    fn empty_window_says_its_own_sentence() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "s", "");

        let err = svc
            .export_meetings_xlsx("UTC", Some(day(2020, 1, 1)), Some(day(2020, 12, 31)))
            .unwrap_err();
        assert_eq!(err.to_string(), "No 1:1s in the selected date range");

        // The empty table's sentence wins over the range's: no meetings at
        // all is a different fact from a range that matched nothing.
        let empty = Service::open_in_memory().unwrap();
        let err = empty
            .export_meetings_xlsx("UTC", Some(day(2020, 1, 1)), Some(day(2020, 12, 31)))
            .unwrap_err();
        assert_eq!(err.to_string(), "No 1:1s to export yet");
    }

    #[test]
    fn person_with_no_meeting_in_range_gets_no_sheet() {
        let svc = Service::open_in_memory().unwrap();
        let ada = person(&svc, "Ada");
        let bob = person(&svc, "Bob");
        meeting(&svc, ada, "2026-11-10T10:30:00Z", None, None, "out", "");
        meeting(&svc, bob, "2026-11-24T10:30:00Z", None, None, "in", "");

        let bytes = svc
            .export_meetings_xlsx("UTC", Some(day(2026, 11, 12)), Some(day(2026, 11, 30)))
            .unwrap();
        assert_eq!(sheet_names(&bytes), vec!["Bob"]);
    }
}
