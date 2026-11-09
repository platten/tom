//! Data access. Every function takes `&Connection`; the service layer owns
//! the `Arc<Mutex<Connection>>`. Tests run these against real migrations.

pub mod calendar;
pub mod items;
pub mod meetings;
pub mod people;
pub mod search;

use crate::error::{Result, TomError};

/// Trim to `None` when blank, `Some(trimmed)` otherwise.
pub(crate) fn clean_opt(s: Option<&str>) -> Option<String> {
    s.map(str::trim).filter(|v| !v.is_empty()).map(str::to_string)
}

/// Trim; error when blank.
pub(crate) fn required_text(value: &str, field: &str) -> Result<String> {
    let v = value.trim();
    if v.is_empty() {
        Err(TomError::Validation(format!("{field} must not be empty")))
    } else {
        Ok(v.to_string())
    }
}

/// Validate an optional email: blank → `None`; must contain `@` and no whitespace.
pub(crate) fn clean_email(email: Option<&str>) -> Result<Option<String>> {
    match clean_opt(email) {
        None => Ok(None),
        Some(e) if e.contains('@') && !e.chars().any(char::is_whitespace) => Ok(Some(e)),
        Some(_) => Err(TomError::Validation("email must contain @ and no spaces".into())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_opt_trims_and_blanks() {
        assert_eq!(clean_opt(Some("  hi ")).as_deref(), Some("hi"));
        assert_eq!(clean_opt(Some("   ")), None);
        assert_eq!(clean_opt(None), None);
    }

    #[test]
    fn required_text_errors_on_blank() {
        assert_eq!(required_text(" ok ", "f").unwrap(), "ok");
        assert!(matches!(required_text("  ", "f"), Err(TomError::Validation(_))));
    }

    #[test]
    fn email_rules() {
        assert_eq!(clean_email(Some(" a@b.co ")).unwrap().as_deref(), Some("a@b.co"));
        assert_eq!(clean_email(Some("")).unwrap(), None);
        assert!(matches!(clean_email(Some("nope")), Err(TomError::Validation(_))));
        assert!(matches!(clean_email(Some("a @b.co")), Err(TomError::Validation(_))));
    }
}
