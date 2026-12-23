use thiserror::Error;

#[derive(Debug, Error)]
pub enum TomError {
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),

    /// The Nitrite document store's own error. Its message is a fragment —
    /// "Failed to initialize Nitrite" means nothing without the family label,
    /// so the prefix the old database errors wore rides in front of it.
    #[error("database error: {0}")]
    Store(#[from] nitrite::errors::NitriteError),

    /// The Nitrite document store's own error. Its message is a fragment —
    /// "Failed to initialize Nitrite" means nothing without the family label,
    /// so the prefix the old database errors wore rides in front of it.
    #[error("database error: {0}")]
    Store(#[from] nitrite::errors::NitriteError),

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
    /// for the user — the app shows it verbatim.
    #[error("{0}")]
    Restore(String),

    #[error("serialization error: {0}")]
    Serialization(#[from] serde_json::Error),

    /// Writing the Excel export: the workbook writer refused. The sentence is
    /// for the user — the writer's own error is technical, and the export is
    /// the only workbook writer here, so one sentence covers it.
    #[error("The Excel workbook could not be written")]
    Xlsx(#[from] rust_xlsxwriter::XlsxError),

    /// The Excel export's refusals: nothing to export, an unknown timezone.
    /// The sentence is for the user — the app shows it verbatim.
    #[error("{0}")]
    Export(String),

    /// A file the app owns — the automatic pre-restore snapshot, so far. Its
    /// message names what the app was trying to do, because a bare OS string
    /// ("Permission denied (os error 13)") tells the user nothing about which
    /// write failed or whether their data is safe.
    #[error("{0}")]
    Io(String),
}

pub type Result<T> = std::result::Result<T, TomError>;
