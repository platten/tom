//! The user-editable schema for a 1:1's note fields.
//!
//! The schema is a JSON file beside the database (`schema.json`), edited by
//! hand: add a field, rename a label, or decide which fields may be emailed
//! out. TOM reads it fresh whenever it is asked, so an edit takes effect the
//! next time a record form opens — no restart. A missing file means the
//! built-in default; a file that exists but cannot be used falls back to the
//! default **and** returns a warning the app shows, because a silently
//! ignored schema edit would be worse than a loud one.

use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

/// Caps on the schema file. It is a hand-edited JSON file beside the
/// database — a display-order handful of note fields — so the byte cap
/// bounds the file before it is read or parsed, the field count is the
/// schema's shape (and no larger than the most fields a meeting's frozen
/// snapshot may carry, which is what restore refuses beyond — the two caps
/// must not drift apart), and the key/label lengths keep one field from
/// embedding a flood in every meeting document written under it. Every
/// refusal flows into the warning-and-default path: a bad schema file never
/// stops the app from opening.
const MAX_SCHEMA_BYTES: usize = 64 * 1024;
const MAX_SCHEMA_FIELDS: usize = 64;
const MAX_FIELD_KEY_LEN: usize = 64;
const MAX_FIELD_LABEL_LEN: usize = 256;

/// One note field: the stable `key` documents store, the `label` shown as the
/// section heading, and `email` — whether this field may be emailed out in
/// the recap. `email` defaults to false: privacy is opt-in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SchemaField {
    pub key: String,
    pub label: String,
    #[serde(default)]
    pub email: bool,
}

/// The whole schema: fields in display order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Schema {
    pub fields: Vec<SchemaField>,
}

impl Schema {
    /// The built-in default — the four fields TOM has always had. Roses,
    /// Thorns and Help Needed are emailable (the recap has always carried
    /// exactly these three); Other Notes is not.
    pub fn default_schema() -> Self {
        Self {
            fields: vec![
                SchemaField { key: "roses".into(), label: "Roses".into(), email: true },
                SchemaField { key: "thorns".into(), label: "Thorns".into(), email: true },
                SchemaField { key: "help_needed".into(), label: "Help Needed".into(), email: true },
                SchemaField { key: "other_notes".into(), label: "Other Notes".into(), email: false },
            ],
        }
    }

    /// Load the schema file at `path`.
    ///
    /// Returns the schema to use plus a warning when the file exists but
    /// could not be used — the default then applies. A missing file is
    /// normal (first run, or a user who deleted it) and is not a warning.
    pub fn load(path: &Path) -> (Self, Option<String>) {
        // The byte cap, by metadata, before the file is read: a huge file
        // must not be read into memory to be refused.
        if let Ok(meta) = std::fs::metadata(path)
            && meta.len() > MAX_SCHEMA_BYTES as u64
        {
            return (
                Self::default_schema(),
                Some(format!(
                    "The schema file is too large to read (over {MAX_SCHEMA_BYTES} bytes); the default schema is in effect."
                )),
            );
        }
        let body = match std::fs::read_to_string(path) {
            Ok(body) => body,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                return (Self::default_schema(), None)
            }
            Err(e) => {
                return (
                    Self::default_schema(),
                    Some(format!(
                        "The schema file could not be read ({e}); the default schema is in effect."
                    )),
                )
            }
        };
        match Self::parse(&body) {
            Ok(schema) => (schema, None),
            Err(detail) => (
                Self::default_schema(),
                Some(format!(
                    "The schema file could not be used ({detail}); the default schema is in effect."
                )),
            ),
        }
    }

    /// Write the default schema to `path` when no file is there yet — the
    /// first-launch layout, where `schema.json` appears beside the database so
    /// there is always a file to edit. An existing file is never touched: a
    /// hand-edited schema stays as the user wrote it, and an unusable one
    /// stays unusable so the warning path can still name it.
    ///
    /// The publish is atomic: the bytes land in a sibling temp file first,
    /// then `link` puts them in place — `link` fails when the destination
    /// appeared in the meantime, the same never-clobber guarantee a plain
    /// create would give, and a write that dies half-way leaves the temp
    /// behind, never a partial `schema.json` for later launches to trip on.
    pub fn ensure_default_file(path: &Path) -> std::io::Result<()> {
        if path.exists() {
            return Ok(());
        }
        let mut body = serde_json::to_string_pretty(&Self::default_schema()).map_err(|e| {
            std::io::Error::other(format!(
                "the default schema could not be serialized: {e}"
            ))
        })?;
        body.push('\n');

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let tmp = path.with_file_name(format!(
            "{}-{}-{stamp}.tmp",
            path.file_name().and_then(|n| n.to_str()).unwrap_or("schema.json"),
            std::process::id()
        ));
        let published = std::fs::write(&tmp, &body).and_then(|()| std::fs::hard_link(&tmp, path));
        let _ = std::fs::remove_file(&tmp);
        match published {
            Ok(()) => Ok(()),
            // The destination appeared between the check above and the link —
            // another open won the race; its file stands and ours is gone.
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Ok(()),
            Err(e) => Err(e),
        }
    }

    /// Parse and validate a schema file's body. Every rejection is a sentence
    /// meant for the warning the app shows, not a `TomError` — a bad schema
    /// file must never stop the app from opening.
    fn parse(body: &str) -> std::result::Result<Self, String> {
        if body.len() > MAX_SCHEMA_BYTES {
            return Err(format!("it is too large to read (over {MAX_SCHEMA_BYTES} bytes)"));
        }
        #[derive(Deserialize)]
        struct File {
            fields: Vec<SchemaField>,
        }
        let file: File =
            serde_json::from_str(body).map_err(|e| format!("it is not valid schema JSON: {e}"))?;
        if file.fields.len() > MAX_SCHEMA_FIELDS {
            return Err(format!(
                "it holds {} fields — a schema holds at most {MAX_SCHEMA_FIELDS}",
                file.fields.len()
            ));
        }
        let mut seen = std::collections::HashSet::new();
        for f in &file.fields {
            if f.key.len() > MAX_FIELD_KEY_LEN {
                return Err(format!(
                    "the field key {:?} is longer than {MAX_FIELD_KEY_LEN} characters",
                    f.key
                ));
            }
            if f.key.is_empty()
                || !f.key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
            {
                return Err(format!(
                    "the field key {:?} must be letters, numbers, _ or -",
                    f.key
                ));
            }
            if f.label.trim().is_empty() {
                return Err(format!("the field {:?} has no label", f.key));
            }
            if f.label.len() > MAX_FIELD_LABEL_LEN {
                return Err(format!(
                    "the field {:?} has a label longer than {MAX_FIELD_LABEL_LEN} characters",
                    f.key
                ));
            }
            if !seen.insert(f.key.clone()) {
                return Err(format!("the field key {:?} appears more than once", f.key));
            }
        }
        Ok(Self { fields: file.fields })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    fn field(key: &str, label: &str, email: bool) -> SchemaField {
        SchemaField { key: key.into(), label: label.into(), email }
    }

    fn default_fields() -> Vec<SchemaField> {
        vec![
            field("roses", "Roses", true),
            field("thorns", "Thorns", true),
            field("help_needed", "Help Needed", true),
            field("other_notes", "Other Notes", false),
        ]
    }

    fn write(dir: &TempDir, body: &str) -> std::path::PathBuf {
        let path = dir.path().join("schema.json");
        std::fs::write(&path, body).unwrap();
        path
    }

    #[test]
    fn the_default_schema_is_the_four_fields_tom_has_always_had() {
        assert_eq!(Schema::default_schema().fields, default_fields());
    }

    #[test]
    fn the_readme_example_matches_the_builtin_schema() {
        let readme = include_str!("../../../README.md");
        let (_, example) = readme.split_once("## Customize your 1:1 notes\n").unwrap_or_else(|| {
            panic!("README must document the default schema under Customize your 1:1 notes")
        });
        let section = example.split("\n## ").next().unwrap();
        let (_, block) = section.split_once("```json\n").expect("README schema JSON block");
        let (json, _) = block.split_once("\n```").expect("end of README schema JSON block");
        assert_eq!(Schema::parse(json).expect("valid README schema"), Schema::default_schema());
    }

    #[test]
    fn a_missing_file_is_the_default_and_not_a_warning() {
        let dir = TempDir::new().unwrap();
        let (schema, warning) = Schema::load(&dir.path().join("schema.json"));
        assert_eq!(schema.fields, default_fields());
        assert_eq!(warning, None);
    }

    #[test]
    fn ensure_default_file_writes_the_builtin_once_and_never_rewrites() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("schema.json");

        // First launch: the file appears, holding the built-in schema.
        Schema::ensure_default_file(&path).unwrap();
        let (schema, warning) = Schema::load(&path);
        assert_eq!(schema, Schema::default_schema());
        assert_eq!(warning, None);

        // A hand edit survives every later open — the file is never rewritten.
        let edited = r#"{"fields": [{"key": "wins", "label": "Wins"}]}"#;
        std::fs::write(&path, edited).unwrap();
        Schema::ensure_default_file(&path).unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), edited);

        // An unusable file stays unusable: the warning path owns it, not this.
        std::fs::write(&path, "{ not json").unwrap();
        Schema::ensure_default_file(&path).unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "{ not json");
    }

    #[test]
    fn a_failed_publish_leaves_no_schema_file_behind() {
        use std::os::unix::fs::PermissionsExt;

        let dir = TempDir::new().unwrap();
        let path = dir.path().join("schema.json");

        // A read-only directory refuses the temp write: the call fails and
        // the directory keeps no schema.json and no temp leftover — a later
        // launch finds the fresh-install state, not a half-written file.
        std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(0o555)).unwrap();
        let result = Schema::ensure_default_file(&path);
        std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(0o755)).unwrap();

        assert!(result.is_err(), "a read-only directory must refuse the write");
        assert!(!path.exists(), "no schema.json may appear");
        assert!(
            std::fs::read_dir(dir.path()).unwrap().next().is_none(),
            "no temp leftover may remain"
        );
    }

    #[test]
    fn a_valid_edit_round_trips_and_email_defaults_to_false() {
        let dir = TempDir::new().unwrap();
        let path = write(
            &dir,
            r#"{
            "fields": [
                {"key": "wins", "label": "Wins"},
                {"key": "blockers", "label": "Blockers", "email": true},
                {"key": "mood", "label": "Mood", "email": false}
            ]
        }"#,
        );
        let (schema, warning) = Schema::load(&path);
        assert_eq!(warning, None);
        assert_eq!(
            schema.fields,
            vec![
                field("wins", "Wins", false),
                field("blockers", "Blockers", true),
                field("mood", "Mood", false),
            ]
        );
    }

    #[test]
    fn an_empty_field_list_is_a_valid_schema() {
        let dir = TempDir::new().unwrap();
        let path = write(&dir, r#"{"fields": []}"#);
        let (schema, warning) = Schema::load(&path);
        assert_eq!(warning, None);
        assert!(schema.fields.is_empty());
    }

    #[test]
    fn oversized_files_and_floods_fall_back_with_a_warning() {
        // Every cap refuses through the warning path — the default applies,
        // the app still opens — and a file just under a cap still loads.
        let dir = TempDir::new().unwrap();

        // Bytes: the cap is checked before the file is read.
        let huge = format!(r#"{{"fields": []}}{}"#, " ".repeat(MAX_SCHEMA_BYTES));
        let path = write(&dir, &huge);
        let (schema, warning) = Schema::load(&path);
        assert_eq!(schema.fields, default_fields());
        assert!(warning.is_some(), "an oversized file needs a warning");

        // Field count: one past the cap refuses.
        let flood: Vec<String> = (0..=MAX_SCHEMA_FIELDS)
            .map(|i| format!(r#"{{"key": "k{i}", "label": "L{i}"}}"#))
            .collect();
        let path = write(&dir, &format!(r#"{{"fields": [{}]}}"#, flood.join(",")));
        let (schema, warning) = Schema::load(&path);
        assert_eq!(schema.fields, default_fields());
        assert!(warning.is_some(), "a field flood needs a warning");

        // Key and label lengths: one character past each refuses.
        let long_key = "a".repeat(MAX_FIELD_KEY_LEN + 1);
        let path = write(&dir, &format!(r#"{{"fields": [{{"key": "{long_key}", "label": "L"}}]}}"#));
        let (schema, warning) = Schema::load(&path);
        assert_eq!(schema.fields, default_fields());
        assert!(warning.is_some(), "a long key needs a warning");

        let long_label = "l".repeat(MAX_FIELD_LABEL_LEN + 1);
        let path = write(&dir, &format!(r#"{{"fields": [{{"key": "k", "label": "{long_label}"}}]}}"#));
        let (schema, warning) = Schema::load(&path);
        assert_eq!(schema.fields, default_fields());
        assert!(warning.is_some(), "a long label needs a warning");

        // At the caps, not past them: still a usable schema.
        let at_cap_key = "a".repeat(MAX_FIELD_KEY_LEN);
        let at_cap_label = "l".repeat(MAX_FIELD_LABEL_LEN);
        let path = write(
            &dir,
            &format!(r#"{{"fields": [{{"key": "{at_cap_key}", "label": "{at_cap_label}"}}]}}"#),
        );
        let (schema, warning) = Schema::load(&path);
        assert_eq!(warning, None);
        assert_eq!(schema.fields.len(), 1);
    }

    #[test]
    fn unusable_files_fall_back_to_the_default_with_a_warning() {
        let dir = TempDir::new().unwrap();
        let bad = [
            r#"{ not json"#,                       // parse error
            r#"{"fields": {}}"#,                   // fields is not an array
            r#"{"no_fields": []}"#,                // the fields key is missing
            r#"{"fields": [{"key": "a", "label": "A"}, {"key": "a", "label": "B"}]}"#, // duplicate key
            r#"{"fields": [{"key": "a", "label": ""}]}"#,    // empty label
            r#"{"fields": [{"key": "a", "label": "   "}]}"#, // whitespace-only label
            r#"{"fields": [{"key": "", "label": "A"}]}"#,    // empty key
            r#"{"fields": [{"key": "has space", "label": "A"}]}"#, // bad key characters
            r#"{"fields": [{"key": "has.dot", "label": "A"}]}"#,
            r#"{"fields": [{"label": "A"}]}"#,     // key missing
            r#"{"fields": [{"key": "a"}]}"#,       // label missing
            r#"{"fields": [{"key": "a", "label": "A", "email": "yes"}]}"#, // email is not a bool
            r#"{"fields": ["a"]}"#,                // an entry that is not an object
        ];
        for body in bad {
            let path = write(&dir, body);
            let (schema, warning) = Schema::load(&path);
            assert_eq!(schema.fields, default_fields(), "the default must apply for: {body}");
            let warning = warning.unwrap_or_else(|| panic!("a warning is required for: {body}"));
            assert!(
                warning.to_lowercase().contains("schema"),
                "the warning must name the schema: {warning}"
            );
        }
    }

    #[test]
    fn a_reload_sees_the_edit_no_restart_needed() {
        let dir = TempDir::new().unwrap();
        let path = write(&dir, r#"{"fields": [{"key": "roses", "label": "Roses", "email": true}]}"#);
        let (first, _) = Schema::load(&path);
        assert_eq!(first.fields, vec![field("roses", "Roses", true)]);
        std::fs::write(&path, r#"{"fields": [{"key": "roses", "label": "Wins", "email": true}]}"#)
            .unwrap();
        let (second, warning) = Schema::load(&path);
        assert_eq!(warning, None);
        assert_eq!(second.fields, vec![field("roses", "Wins", true)]);
    }
}