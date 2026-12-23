//! Storage: a Nitrite embedded NoSQL document store — the Rust port of the
//! long-standing Java database. Collections mirror the old SQL tables one
//! for one; every document carries an explicit `id` (the legacy i64 primary
//! key) handed out as one past the collection's current maximum, so a
//! restored or imported row keeps its identity and the next create can never
//! collide with it.
//!
//! Tests use `open_in_memory()` so they exercise the same open path the app
//! does, minus the Fjall files. The one-time import of a pre-Nitrite `tom.db`
//! lives in `repository::import` and runs off `open_file`.

use std::path::{Path, PathBuf};

use nitrite::collection::{Document, NitriteCollection};
use nitrite::errors::NitriteResult;
use nitrite::filter::all;
use nitrite::nitrite::Nitrite;
use nitrite::transaction::NitriteTransaction;
use nitrite_fjall_adapter::FjallModule;

use crate::error::Result;

/// The people collection.
pub const PEOPLE: &str = "people";
/// The meetings collection — documents carry a `fields` array of note-field
/// snapshots (see `domain::MeetingField`).
pub const MEETINGS: &str = "meetings";
/// The action-items collection.
pub const ACTION_ITEMS: &str = "action_items";
/// The calendar feeds collection.
pub const CALENDAR_FEEDS: &str = "calendar_feeds";
/// The calendar events collection.
pub const CALENDAR_EVENTS: &str = "calendar_events";
/// The preferences collection — one document per key, the three-state shape
/// the old settings table had (absent / null / value).
pub const SETTINGS: &str = "settings";
/// The skipped-days collection: (person, date) markers.
pub const SKIPPED_DATES: &str = "person_skipped_dates";
/// Bookkeeping that is not user content: the legacy-import marker lives here.
pub const META: &str = "meta";

const ALL_COLLECTIONS: [&str; 8] = [
    PEOPLE,
    MEETINGS,
    ACTION_ITEMS,
    CALENDAR_FEEDS,
    CALENDAR_EVENTS,
    SETTINGS,
    SKIPPED_DATES,
    META,
];

/// An open Nitrite database plus the directory it lives in — the directory
/// `schema.json` is looked for, when there is one (an in-memory store has no
/// directory and always answers the built-in default schema).
pub struct Store {
    db: Nitrite,
    directory: Option<PathBuf>,
}

impl Store {
    /// Open (creating) an in-memory store. Used by tests and the bridge smoke
    /// test; nothing is written to disk and there is no schema file.
    pub fn open_in_memory() -> Result<Store> {
        let db = Nitrite::builder().open_or_create(None, None)?;
        let store = Store { db, directory: None };
        store.ensure_collections()?;
        Ok(store)
    }

    /// Open (creating) a file-backed store whose Fjall files live at `path` —
    /// a *directory*, not a file: Fjall is an LSM tree. The parent of `path`
    /// is the directory `schema.json` is looked for beside the store.
    pub fn open_file(path: &Path) -> Result<Store> {
        let storage = FjallModule::with_config()
            .db_path(&path.to_string_lossy())
            .build();
        let db = Nitrite::builder().load_module(storage).open_or_create(None, None)?;
        let store = Store {
            db,
            directory: path.parent().map(|p| p.to_path_buf()),
        };
        store.ensure_collections()?;
        Ok(store)
    }

    /// Get (creating) a collection by name.
    pub fn collection(&self, name: &str) -> Result<NitriteCollection> {
        Ok(self.db.collection(name)?)
    }

    /// The directory the store lives in, or `None` in memory.
    pub fn directory(&self) -> Option<&Path> {
        self.directory.as_deref()
    }

    /// Close the store, flushing whatever the backend holds back.
    pub fn close(&self) -> Result<()> {
        Ok(self.db.close()?)
    }

    /// Run `f` inside a transaction — committed on `Ok`, rolled back on
    /// `Err`, the all-or-nothing shape the old SQL transactions gave. The
    /// closure works with Nitrite's own error type; domain validation
    /// belongs before the call, so a refusal writes nothing at all.
    pub fn transaction<F, R>(&self, f: F) -> Result<R>
    where
        F: FnOnce(&NitriteTransaction) -> NitriteResult<R>,
    {
        Ok(self.db.with_session(|session| {
            let tx = session.begin_transaction()?;
            let result = f(&tx);
            if result.is_err() {
                // `with_session` rolls the session back anyway; this makes
                // the intent explicit at the transaction, not the session.
                let _ = tx.rollback();
                return result;
            }
            tx.commit()?;
            result
        })?)
    }

    /// Every collection exists after an open, whether this was the first open
    /// or the hundredth — a reader must never have to ask "does this exist".
    fn ensure_collections(&self) -> Result<()> {
        for name in ALL_COLLECTIONS {
            self.db.collection(name)?;
        }
        Ok(())
    }
}

/// Every document of a collection, in storage order. The collections hold one
/// person's 1:1 history — hundreds of documents, not millions — so reading a
/// collection whole is the honest baseline every query filters from.
pub fn all_documents(store: &Store, collection: &str) -> Result<Vec<Document>> {
    let cursor = store.collection(collection)?.find(all())?;
    let mut docs = Vec::new();
    for doc in cursor {
        docs.push(doc?);
    }
    Ok(docs)
}

#[cfg(test)]
mod tests {
    use super::*;
    use nitrite::doc;

    #[test]
    fn an_in_memory_store_opens_with_every_collection() {
        let store = Store::open_in_memory().unwrap();
        for name in ALL_COLLECTIONS {
            assert!(store.db.has_collection(name).unwrap(), "{name} missing");
        }
        assert!(store.directory().is_none());
    }

    #[test]
    fn a_file_store_is_reopenable_and_keeps_its_documents() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("nitrite");

        {
            let store = Store::open_file(&path).unwrap();
            assert_eq!(store.directory(), Some(dir.path()));
            let mut doc = doc! { "id": 1_i64, "name": "Ada" };
            doc.put("name", "Ada").unwrap();
            store.collection(PEOPLE).unwrap().insert(doc).unwrap();
            store.close().unwrap();
        }

        // Reopening must not lose the document — the files are the store.
        let store = Store::open_file(&path).unwrap();
        let docs = all_documents(&store, PEOPLE).unwrap();
        assert_eq!(docs.len(), 1);
        assert_eq!(docs[0].get("name").unwrap().as_string().unwrap(), "Ada");
    }

    #[test]
    fn all_documents_reads_a_collection_back() {
        let store = Store::open_in_memory().unwrap();
        let collection = store.collection(MEETINGS).unwrap();
        for id in [1_i64, 2, 3] {
            let mut doc = Document::new();
            doc.put("id", id).unwrap();
            doc.put("summary", format!("meeting {id}")).unwrap();
            collection.insert(doc).unwrap();
        }
        let docs = all_documents(&store, MEETINGS).unwrap();
        assert_eq!(docs.len(), 3);
    }
}