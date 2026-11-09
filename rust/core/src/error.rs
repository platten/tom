use thiserror::Error;

#[derive(Debug, Error)]
pub enum TomError {
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),

    #[error("migration error: {0}")]
    Migration(#[from] rusqlite_migration::Error),

    #[error("{} with id {id} not found", entity)]
    NotFound { entity: &'static str, id: i64 },

    #[error("validation error: {0}")]
    Validation(String),

    #[error("invalid date/time: {0}")]
    Time(#[from] chrono::ParseError),

    #[error("invalid calendar data: {0}")]
    Calendar(String),

    /// Reading or applying a JSON backup: the file is wrong, or the restore it
    /// asked for would not leave a consistent database. The message is written
    /// for the user — it is what the app shows in a snack bar.
    #[error("{0}")]
    Restore(String),

    #[error("serialization error: {0}")]
    Serialization(#[from] serde_json::Error),
}

pub type Result<T> = std::result::Result<T, TomError>;
