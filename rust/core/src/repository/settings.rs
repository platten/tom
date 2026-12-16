//! Preferences: one small collection of key/value documents, read and written
//! through typed functions rather than handed out as strings.
//!
//! Three preferences exist — how often to check URL feeds on the app's own
//! schedule, the user's own email address (the recap's CC), and the Obsidian
//! folder its 1:1 notes ride into — so this module is written for all three
//! and the *collection* stays the general part: a fourth preference adds a
//! function here, not a migration.
//!
//! The three states of a preference are the point of the shape (the old
//! `0003_settings.sql` said the same for its rows): no document means nobody
//! has ever chosen, a document whose `value` is `Null` means the user chose
//! "never", and a number or text value means exactly that.

use std::collections::HashSet;

use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::NitriteResult;
use nitrite::filter::all;
use nitrite::transaction::NitriteTransaction;

use crate::db::{SETTINGS, Store, all_documents};
use crate::error::{Result, TomError};

/// The key the automatic feed check runs on.
const REFRESH_MINUTES_KEY: &str = "feed_refresh_minutes";

/// The key the user's own email address runs on — the recap's CC.
const USER_EMAIL_KEY: &str = "user_email";

/// The key the Obsidian vault folder choice runs on — the folder TOM writes
/// its 1:1 markdown notes into. Like the other two, a machine choice: which
/// folder on *this* computer holds the vault is not content the JSON backup
/// is a snapshot of.
const OBSIDIAN_FOLDER_KEY: &str = "obsidian_folder";

/// The key holding the feed sources a restore installed paused: a backup's
/// URL feeds arrive with the file's contents, not with this machine's user,
/// so nothing fetches them on its own until the user asks. The value is an
/// array of source strings; a source leaves it the moment a sync of that
/// feed succeeds — a manual fetch, or a paste carrying it in — which is the
/// user approving the destination.
const PAUSED_FEED_SOURCES_KEY: &str = "paused_feed_sources";

/// What a database in which nobody has chosen does: check hourly, which is what
/// every build of this app has done since automatic refresh existed, so upgrading
/// changes nobody's behaviour.
pub const DEFAULT_REFRESH_MINUTES: i64 = 60;

/// The shortest interval that can be *written*. Below it there is no point: a
/// timer that fires every zero minutes is not a schedule but a loop, and the fetch
/// it starts cannot finish faster than it is started.
const MIN_REFRESH_MINUTES: i64 = 1;

/// A week. Beyond that the honest choice is "never" with the buttons still there:
/// a timer whose next tick is next month is not refresh, it is a way of forgetting.
const MAX_REFRESH_MINUTES: i64 = 7 * 24 * 60;

/// The stored value for a key, or `None` when no document exists for it — the
/// absent-document state that means "nobody has ever chosen".
fn stored(store: &Store, key: &str) -> Result<Option<Value>> {
    Ok(all_documents(store, SETTINGS)?
        .into_iter()
        .find(|d| {
            d.get("key")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .as_deref()
                == Some(key)
        })
        .map(|d| d.get("value").unwrap_or(Value::Null)))
}

/// One document per key, however often it was rewritten: find it and put the
/// new value in, or write it fresh.
fn write_preference(store: &Store, key: &str, value: Value) -> Result<()> {
    match all_documents(store, SETTINGS)?
        .into_iter()
        .find(|d| {
            d.get("key")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .as_deref()
                == Some(key)
        }) {
        Some(mut doc) => {
            doc.put("value", value)?;
            store.collection(SETTINGS)?.update_one(&doc, false)?;
        }
        None => {
            let mut doc = Document::new();
            doc.put("key", key)?;
            doc.put("value", value)?;
            store.collection(SETTINGS)?.insert(doc)?;
        }
    }
    Ok(())
}

/// Minutes between automatic checks of URL feeds, or `None` for "never on its
/// own".
///
/// A number outside the writable bounds is clamped instead of refused: this value
/// is read on the way to the first frame, and a preference that cannot be read is
/// not worth a launch that fails. The clamp still honors it as far as it can —
/// `0` becomes a minute, not an hour — so a hand-edited document says something
/// about what runs rather than nothing.
pub fn refresh_minutes(store: &Store) -> Result<Option<i64>> {
    Ok(match stored(store, REFRESH_MINUTES_KEY)? {
        None => Some(DEFAULT_REFRESH_MINUTES),
        Some(Value::Null) => None,
        Some(Value::I64(minutes)) => Some(minutes.clamp(MIN_REFRESH_MINUTES, MAX_REFRESH_MINUTES)),
        // Text, a float, or anything else — a document nothing here wrote. It
        // has to be answered somehow, and the answer is what an absent document
        // means.
        Some(_) => Some(DEFAULT_REFRESH_MINUTES),
    })
}

/// Stores the choice: a number of minutes, or `None` for the "never" document —
/// which is written, not deleted, precisely so that this function's idea of "no
/// choice" stays the one thing only a fresh database has.
pub fn set_refresh_minutes(store: &Store, minutes: Option<i64>) -> Result<()> {
    if minutes.is_some_and(|m| !(MIN_REFRESH_MINUTES..=MAX_REFRESH_MINUTES).contains(&m)) {
        return Err(TomError::Validation(format!(
            "a check interval must be between {MIN_REFRESH_MINUTES} minute and \
             {} days, or never",
            MAX_REFRESH_MINUTES / (24 * 60)
        )));
    }
    write_preference(store, REFRESH_MINUTES_KEY, minutes.map(Value::I64).unwrap_or(Value::Null))
}

/// The user's own email address — the recap's CC — or `None` when nobody has
/// chosen one.
///
/// A document that holds something else — a hand-edited number — answers `None`
/// rather than raising, the same discipline `refresh_minutes` keeps on the way
/// to the first frame.
pub fn user_email(store: &Store) -> Result<Option<String>> {
    Ok(match stored(store, USER_EMAIL_KEY)? {
        Some(Value::String(text)) if !text.trim().is_empty() => Some(text),
        // Absent, the chosen-blank Null, or a hand-written non-text document:
        // all answer "no address", which is the only reading any of them
        // carries.
        _ => None,
    })
}

/// Writes the address: trimmed, and blank-is-nothing — an empty or whitespace-only
/// value is written as the Null document, so clearing the field is a chosen "no CC",
/// never a silently deleted document. The store is the source of truth; the settings
/// screen writes through as the user types.
pub fn set_user_email(store: &Store, email: Option<&str>) -> Result<()> {
    let cleaned = email
        .map(str::trim)
        .filter(|trimmed| !trimmed.is_empty());
    write_preference(
        store,
        USER_EMAIL_KEY,
        cleaned
            .map(|trimmed| Value::String(trimmed.to_string()))
            .unwrap_or(Value::Null),
    )
}

/// The chosen Obsidian folder's path — the folder the 1:1 markdown notes ride
/// into — or `None` when nobody has chosen one, which is how the export stays
/// off. A document that holds something else — a hand-edited number — answers
/// `None` rather than raising, the same discipline `user_email` keeps.
pub fn obsidian_folder(store: &Store) -> Result<Option<String>> {
    Ok(match stored(store, OBSIDIAN_FOLDER_KEY)? {
        Some(Value::String(text)) if !text.trim().is_empty() => Some(text),
        // Absent, the chosen-blank Null, or a hand-written non-text document:
        // all answer "no folder", the only reading any of them carries.
        _ => None,
    })
}

/// Writes the folder choice: trimmed, and blank-is-nothing — an empty or
/// whitespace-only value is written as the Null document, so turning the export
/// off is a chosen "no folder", never a silently deleted document. The store is
/// the source of truth; the settings screen writes through when a folder is
/// picked.
pub fn set_obsidian_folder(store: &Store, folder: Option<&str>) -> Result<()> {
    let cleaned = folder
        .map(str::trim)
        .filter(|trimmed| !trimmed.is_empty());
    write_preference(
        store,
        OBSIDIAN_FOLDER_KEY,
        cleaned
            .map(|trimmed| Value::String(trimmed.to_string()))
            .unwrap_or(Value::Null),
    )
}

/// The feed sources installed paused: a reader for the set the restore wrote,
/// so the app's fetch gate can ask it before asking a URL on its own.
pub fn paused_feed_sources(store: &Store) -> Result<Vec<String>> {
    Ok(match stored(store, PAUSED_FEED_SOURCES_KEY)? {
        Some(Value::Array(items)) => items
            .iter()
            .filter_map(|v| v.as_string().cloned())
            .collect(),
        _ => Vec::new(),
    })
}

/// Installs the paused sources inside an open transaction — the restore's own
/// write, so the pause lands with the feeds it pauses or not at all. Sources
/// already paused stay paused (the set is a set); the document is written so
/// the key's presence means "this store decided", the same discipline the
/// other preferences keep.
pub(crate) fn pause_feed_sources_in(
    tx: &NitriteTransaction,
    sources: &[String],
) -> NitriteResult<()> {
    if sources.is_empty() {
        return Ok(());
    }
    let collection = tx.collection(SETTINGS)?;
    let existing = collection
        .find(all())?
        .filter_map(|d| d.ok())
        .find(|d| {
            d.get("key")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .as_deref()
                == Some(PAUSED_FEED_SOURCES_KEY)
        });
    let mut merged: Vec<Value> = match &existing {
        Some(doc) => match doc.get("value").unwrap_or(Value::Null) {
            Value::Array(items) => items.clone(),
            _ => Vec::new(),
        },
        None => Vec::new(),
    };
    let mut known: HashSet<String> = merged
        .iter()
        .filter_map(|v| v.as_string().cloned())
        .collect();
    for source in sources {
        if known.insert(source.clone()) {
            merged.push(Value::String(source.clone()));
        }
    }
    match existing {
        Some(mut doc) => {
            doc.put("value", Value::Array(merged))?;
            collection.update_one(&doc, false)?;
            Ok(())
        }
        None => {
            let mut doc = Document::new();
            doc.put("key", PAUSED_FEED_SOURCES_KEY)?;
            doc.put("value", Value::Array(merged))?;
            collection.insert(doc)?;
            Ok(())
        }
    }
}

/// Lifts the pause on one source: a sync of the feed succeeded, so its
/// destination was asked and answered — the user approving it, by a manual
/// fetch or by pasting it in. Absent or already-free sources are a no-op: the
/// record exists to be lifted, never to accumulate.
pub fn resume_feed_source(store: &Store, source: &str) -> Result<()> {
    let Some(mut doc) = all_documents(store, SETTINGS)?
        .into_iter()
        .find(|d| {
            d.get("key")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .as_deref()
                == Some(PAUSED_FEED_SOURCES_KEY)
        })
    else {
        return Ok(());
    };
    let remaining: Vec<Value> = match doc.get("value").unwrap_or(Value::Null) {
        Value::Array(items) => items
            .into_iter()
            .filter(|v| v.as_string().is_none_or(|s| s != source))
            .collect(),
        _ => return Ok(()),
    };
    doc.put("value", Value::Array(remaining))?;
    store.collection(SETTINGS)?.update_one(&doc, false)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db;
    use nitrite::filter::all;

    #[test]
    fn an_unchosen_interval_reads_as_the_hour_it_always_was() {
        let store = db::Store::open_in_memory().unwrap();
        assert_eq!(refresh_minutes(&store).unwrap(), Some(DEFAULT_REFRESH_MINUTES));
        // And the default is the hour every earlier build used, so that a fresh
        // read of an old database cannot change what it does.
        assert_eq!(DEFAULT_REFRESH_MINUTES, 60);
    }

    #[test]
    fn never_is_a_chosen_thing_and_not_an_absent_one() {
        let store = db::Store::open_in_memory().unwrap();
        set_refresh_minutes(&store, None).unwrap();
        assert_eq!(refresh_minutes(&store).unwrap(), None);
        // The document is still there, saying Null — which is what lets an
        // interval be chosen afterwards without anything having to remember
        // the old one.
        assert!(matches!(stored(&store, REFRESH_MINUTES_KEY).unwrap(), Some(Value::Null)));

        set_refresh_minutes(&store, Some(15)).unwrap();
        assert_eq!(refresh_minutes(&store).unwrap(), Some(15));
        // One document per key, however often it was rewritten.
        assert_eq!(all_documents(&store, SETTINGS).unwrap().len(), 1);
    }

    #[test]
    fn an_interval_outside_the_bounds_is_refused_in_words() {
        let store = db::Store::open_in_memory().unwrap();
        for minutes in [0, -1, MAX_REFRESH_MINUTES + 1] {
            let err = set_refresh_minutes(&store, Some(minutes)).unwrap_err();
            assert!(
                err.to_string().contains("must be between 1 minute and 7 days"),
                "{minutes}: {err}"
            );
        }
        // Refused means nothing written, so the app keeps its previous answer.
        assert_eq!(refresh_minutes(&store).unwrap(), Some(DEFAULT_REFRESH_MINUTES));
        // The bounds themselves are writable, and so is "never".
        assert!(set_refresh_minutes(&store, Some(MIN_REFRESH_MINUTES)).is_ok());
        assert!(set_refresh_minutes(&store, Some(MAX_REFRESH_MINUTES)).is_ok());
        assert!(set_refresh_minutes(&store, None).is_ok());
    }

    #[test]
    fn a_document_written_by_hand_is_answered_rather_than_raising() {
        // Written straight in, past this module — how a document gets here if
        // somebody edits the store, or if a future build narrows the bounds.
        // None of these may turn into an error on the way to the first frame.
        let store = db::Store::open_in_memory().unwrap();
        let cases: [(Value, Option<i64>); 6] = [
            (Value::I64(0), Some(MIN_REFRESH_MINUTES)),
            (Value::I64(-4), Some(MIN_REFRESH_MINUTES)),
            (Value::I64(999999), Some(MAX_REFRESH_MINUTES)),
            (Value::String("abc".into()), Some(DEFAULT_REFRESH_MINUTES)),
            (Value::F64(20.5), Some(DEFAULT_REFRESH_MINUTES)),
            (Value::Null, None),
        ];
        for (written, expected) in cases {
            store.collection(SETTINGS).unwrap().remove(all(), false).unwrap();
            let mut doc = Document::new();
            doc.put("key", REFRESH_MINUTES_KEY).unwrap();
            // The label is captured before `written` moves into the document.
            let label = format!("{written:?}");
            doc.put("value", written).unwrap();
            store.collection(SETTINGS).unwrap().insert(doc).unwrap();
            assert_eq!(refresh_minutes(&store).unwrap(), expected, "{label}");
        }
    }

    #[test]
    fn an_unchosen_address_reads_as_no_address() {
        let store = db::Store::open_in_memory().unwrap();
        assert_eq!(user_email(&store).unwrap(), None);
    }

    #[test]
    fn an_address_round_trips_and_clearing_writes_the_blank_document() {
        let store = db::Store::open_in_memory().unwrap();
        set_user_email(&store, Some("ada@example.com")).unwrap();
        assert_eq!(user_email(&store).unwrap().as_deref(), Some("ada@example.com"));
        // Trimming and blank-is-nothing happen at the write: a padded or
        // whitespace-only answer stores the clean document, never the raw
        // string.
        set_user_email(&store, Some("  ada@example.com  ")).unwrap();
        assert_eq!(user_email(&store).unwrap().as_deref(), Some("ada@example.com"));
        set_user_email(&store, Some("   ")).unwrap();
        assert_eq!(user_email(&store).unwrap(), None);
        // The cleared document is the chosen-blank Null, not a deletion — the
        // same discipline the interval's "never" keeps.
        assert!(matches!(stored(&store, USER_EMAIL_KEY).unwrap(), Some(Value::Null)));
        // One document per key, however often it was rewritten.
        assert_eq!(all_documents(&store, SETTINGS).unwrap().len(), 1);
    }

    #[test]
    fn a_hand_edited_non_text_address_document_answers_no_address() {
        // A number where the address belongs — how a hand edit lands here. The
        // read answers "no address" rather than raising or inventing one.
        let store = db::Store::open_in_memory().unwrap();
        let mut doc = Document::new();
        doc.put("key", USER_EMAIL_KEY).unwrap();
        doc.put("value", 42_i64).unwrap();
        store.collection(SETTINGS).unwrap().insert(doc).unwrap();
        assert_eq!(user_email(&store).unwrap(), None);
    }

    #[test]
    fn an_unchosen_folder_reads_as_no_folder() {
        let store = db::Store::open_in_memory().unwrap();
        assert_eq!(obsidian_folder(&store).unwrap(), None);
    }

    #[test]
    fn a_folder_round_trips_and_clearing_writes_the_blank_document() {
        let store = db::Store::open_in_memory().unwrap();
        set_obsidian_folder(&store, Some("/Users/ada/Vault")).unwrap();
        assert_eq!(
            obsidian_folder(&store).unwrap().as_deref(),
            Some("/Users/ada/Vault")
        );
        // Trimming and blank-is-nothing happen at the write.
        set_obsidian_folder(&store, Some("  /Users/ada/Vault  ")).unwrap();
        assert_eq!(
            obsidian_folder(&store).unwrap().as_deref(),
            Some("/Users/ada/Vault")
        );
        set_obsidian_folder(&store, Some("   ")).unwrap();
        assert_eq!(obsidian_folder(&store).unwrap(), None);
        // The cleared document is the chosen-blank Null, not a deletion — the
        // same discipline the address's "no CC" keeps.
        assert!(matches!(stored(&store, OBSIDIAN_FOLDER_KEY).unwrap(), Some(Value::Null)));
        // One document per key, however often it was rewritten.
        assert_eq!(all_documents(&store, SETTINGS).unwrap().len(), 1);
    }

    #[test]
    fn a_hand_edited_non_text_folder_document_answers_no_folder() {
        // A number where the folder belongs — how a hand edit lands here. The
        // read answers "no folder" rather than raising or inventing one.
        let store = db::Store::open_in_memory().unwrap();
        let mut doc = Document::new();
        doc.put("key", OBSIDIAN_FOLDER_KEY).unwrap();
        doc.put("value", 42_i64).unwrap();
        store.collection(SETTINGS).unwrap().insert(doc).unwrap();
        assert_eq!(obsidian_folder(&store).unwrap(), None);
    }

    #[test]
    fn paused_feed_sources_set_and_lift_without_accumulating() {
        let store = db::Store::open_in_memory().unwrap();
        // Nothing paused reads as the empty set, not an error.
        assert!(paused_feed_sources(&store).unwrap().is_empty());

        // A restore's write lands inside its transaction; pausing the same
        // source twice is the set it already was — one document, no dupes.
        store
            .transaction(|tx| {
                pause_feed_sources_in(tx, &["https://a/feed.ics".to_string()])
            })
            .unwrap();
        store
            .transaction(|tx| {
                pause_feed_sources_in(tx, &["https://a/feed.ics".to_string()])
            })
            .unwrap();
        assert_eq!(
            paused_feed_sources(&store).unwrap(),
            vec!["https://a/feed.ics".to_string()]
        );

        // Lifting the pause empties the set; lifting an unpaused source is a
        // no-op, and reading after is still the empty set.
        resume_feed_source(&store, "https://a/feed.ics").unwrap();
        assert!(paused_feed_sources(&store).unwrap().is_empty());
        resume_feed_source(&store, "https://never/paused.ics").unwrap();
        assert!(paused_feed_sources(&store).unwrap().is_empty());
    }
}