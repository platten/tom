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

const HEADERS: [&str; 9] = [
    "Date",
    "Time",
    "Summary",
    "Duration (min)",
    "Channel",
    "Roses",
    "Thorns",
    "Help Needed",
    "Other Notes",
];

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
) -> Result<Vec<u8>> {
    let mut workbook = Workbook::new();
    let bold = Format::new().set_bold();
    let blank = Format::new();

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
        for (col, header) in HEADERS.iter().enumerate() {
            worksheet.write_with_format(0, col as u16, *header, &bold)?;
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
            worksheet.write_string(row, 5, &m.roses_md)?;
            worksheet.write_string(row, 6, &m.thorns_md)?;
            worksheet.write_string(row, 7, &m.help_needed_md)?;
            worksheet.write_string(row, 8, &m.other_notes_md)?;
        }
    }
    Ok(workbook.save_to_buffer()?)
}

#[cfg(test)]
mod tests {
    use crate::domain::{Cadence, parse_dt};
    use crate::repository::meetings::MeetingDraft;
    use crate::repository::people::PersonDraft;
    use crate::service::Service;
    use calamine::{Data, Reader};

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
            roses_md: String::new(),
            thorns_md: String::new(),
            help_needed_md: String::new(),
            other_notes_md: notes.into(),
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

        let bytes = svc.export_meetings_xlsx("UTC").unwrap();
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

        let bytes = svc.export_meetings_xlsx("UTC").unwrap();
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
        let bytes = svc.export_meetings_xlsx("UTC").unwrap();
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
        let bytes = svc.export_meetings_xlsx("Pacific/Kiritimati").unwrap();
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

        let bytes = svc.export_meetings_xlsx("UTC").unwrap();
        // Other Notes is the ninth column; the three new note columns stay
        // empty for a meeting that only ever wrote other notes.
        let row = &rows(&bytes, "Ada")[1];
        assert_eq!(row[8], notes);
        assert_eq!(&row[5..8], ["", "", ""]);
    }

    #[test]
    fn empty_database_refuses_with_the_users_sentence() {
        let svc = Service::open_in_memory().unwrap();
        let err = svc.export_meetings_xlsx("UTC").unwrap_err();
        assert_eq!(err.to_string(), "No 1:1s to export yet");
    }

    #[test]
    fn unknown_timezone_is_refused() {
        let svc = Service::open_in_memory().unwrap();
        let err = svc.export_meetings_xlsx("Not/AZone").unwrap_err();
        assert!(
            err.to_string().starts_with("Unknown timezone:"),
            "got {:?}",
            err.to_string()
        );
    }
}
