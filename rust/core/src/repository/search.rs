//! Search over the stored documents — a controlled scan, not an index.
//!
//! User queries are treated as plain text, never as query syntax: each
//! whitespace-separated word is folded (case and diacritics, the way the old
//! FTS5 tokenizer's `remove_diacritics 2` did) and matched as a prefix
//! against the folded tokens of what is searched — "rev" finds "review".
//! Every word must match somewhere in a document for it to be a hit, which
//! makes stray punctuation harmless.
//!
//! What each entity searches: people search their name and notes (archived
//! people are skipped, like `people::list`); meetings search their summary
//! and every note-field value; items search their text. A hit carries a
//! `<mark>`-marked snippet of where the query hit, token-for-token the way
//! the old FTS5 snippets were.
//!
//! Ranking approximates bm25's shape — best-first, stable ties — without an
//! index to feed: matches in the entity's primary field (name, summary,
//! text) count most, then total matches, then the older document. The
//! collections hold one person's 1:1s — hundreds of documents — so the scan
//! is the honest plan.

use unicode_normalization::UnicodeNormalization;

use crate::db::{Store, all_documents};
use crate::domain::{ActionItem, Meeting, Person};
use crate::error::{Result, TomError};
use crate::repository::{items, meetings, people};
use serde::{Deserialize, Serialize};

/// A row plus a `<mark>`-marked snippet of where the query hit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonHit {
    pub person: Person,
    pub snippet: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MeetingHit {
    pub meeting: Meeting,
    pub snippet: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemHit {
    pub item: ActionItem,
    pub snippet: String,
}

/// The three sections of a unified search, each ranked best-first.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SearchResults {
    pub people: Vec<PersonHit>,
    pub meetings: Vec<MeetingHit>,
    pub items: Vec<ItemHit>,
}

/// Combining marks — the diacritics NFD peeled off a base letter. The common
/// blocks cover every script a 1:1 note is likely to hold.
fn is_combining(c: char) -> bool {
    matches!(
        c as u32,
        0x0300..=0x036F   // Combining Diacritical Marks
            | 0x1AB0..=0x1AFF
            | 0x1DC0..=0x1DFF
            | 0x20D0..=0x20F0
            | 0xFE20..=0xFE2F
    )
}

/// Fold a string the way the old tokenizer did: decompose (NFD), drop
/// combining marks, lowercase, and split on everything that is not a letter
/// or digit. "Müller" folds to the same tokens as "muller".
fn fold_tokens(text: &str) -> Vec<String> {
    token_pairs(text)
        .into_iter()
        .map(|(_, folded)| folded)
        .collect()
}

/// Tokens as (as-written, folded) pairs. The snippet writes the token as the
/// document spelled it and matches on the folded form — the way the old FTS5
/// snippet reproduced the source text while its index matched case-insensitively.
fn token_pairs(text: &str) -> Vec<(String, String)> {
    split_original(text)
        .into_iter()
        .map(|original| {
            let folded = original
                .nfd()
                .filter(|c| !is_combining(*c))
                .flat_map(|c| c.to_lowercase())
                .collect();
            (original, folded)
        })
        .collect()
}

/// Split on everything that is not a letter or digit — but a combining mark
/// is part of the token it sits on, not a separator, because it folds away
/// rather than ending a word.
fn split_original(text: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    for c in text.chars() {
        if c.is_alphanumeric() || is_combining(c) {
            current.push(c);
        } else if !current.is_empty() {
            tokens.push(std::mem::take(&mut current));
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

/// The query's words, folded into prefix terms. A word of pure punctuation
/// folds to nothing and is dropped; a query with no terms left is a refusal,
/// the same sentence `build_match` gave.
fn query_terms(query: &str) -> Result<Vec<String>> {
    let terms: Vec<String> = query.split_whitespace().flat_map(fold_tokens).collect();
    if terms.is_empty() {
        return Err(TomError::Validation("search query must not be empty".into()));
    }
    Ok(terms)
}

/// Does a document's folded tokens match every query term? A term matches
/// when it is a prefix of one of the tokens — "rev" finds "review". The
/// caller's token pairs come from `token_pairs`, folded once per string.
fn text_matches(terms: &[String], pairs: &[(String, String)]) -> bool {
    terms.iter().all(|term| {
        pairs
            .iter()
            .any(|(_, folded)| folded.starts_with(term.as_str()))
    })
}

/// How many of the query's terms prefix-match these token pairs.
fn match_count(terms: &[String], pairs: &[(String, String)]) -> usize {
    terms
        .iter()
        .filter(|term| pairs.iter().any(|(_, folded)| folded.starts_with(term.as_str())))
        .count()
}

/// The `<mark>`-marked window of where the query hit — the old
/// `snippet(..., -1, '<mark>', '</mark>', '…', 12)` shape, measured against
/// FTS5 itself: a text of at most twelve tokens comes back whole, and a
/// longer one gives a twelve-token window pinned to the start while the
/// match sits inside the first twelve tokens, sliding to five tokens before
/// the match beyond that and clamped to the text's end. `…` marks each end
/// the window truly cut. Matched tokens are written as the document spelled
/// them; the fold is what matched, not what is shown.
fn snippet_for(terms: &[String], pairs: &[(String, String)]) -> String {
    const BUDGET: usize = 12;
    let Some(first) = pairs.iter().position(|(_, folded)| {
        terms.iter().any(|term| folded.starts_with(term.as_str()))
    }) else {
        return String::new();
    };
    let (start, end) = if pairs.len() <= BUDGET {
        (0, pairs.len())
    } else if first < BUDGET {
        (0, BUDGET)
    } else {
        let start = (first - 5).min(pairs.len() - BUDGET);
        (start, start + BUDGET)
    };
    let mut out = String::new();
    if start > 0 {
        // FTS5 pins the ellipsis to its token — "…mu", never "… mu".
        out.push('…');
    }
    for (i, (original, folded)) in pairs[start..end].iter().enumerate() {
        if i > 0 {
            out.push(' ');
        }
        if terms.iter().any(|term| folded.starts_with(term.as_str())) {
            out.push_str("<mark>");
            out.push_str(original);
            out.push_str("</mark>");
        } else {
            out.push_str(original);
        }
    }
    if end < pairs.len() {
        out.push('…');
    }
    out
}

/// Which part's token pairs a snippet draws from: the one holding the most
/// token matches, ties to the earliest. FTS5 indexed each column on its own
/// and `snippet(-1)` drew from the column with the most matches, so the scan
/// picks the same part — the summary and the blank fields do not leak into
/// a note's snippet. A hit is only reported when some part matches (the
/// join separates parts with a newline, so no token spans two), which makes
/// the `None` unreachable; the caller stands the joined text in for it.
fn snippet_part(terms: &[String], parts: &[Vec<(String, String)>]) -> Option<usize> {
    let mut best: Option<(usize, usize)> = None;
    for (i, pairs) in parts.iter().enumerate() {
        let matches = match_count(terms, pairs);
        if matches > 0 && best.map_or(true, |(b, _)| matches > b) {
            best = Some((matches, i));
        }
    }
    best.map(|(_, i)| i)
}

/// Rank one section: primary-field matches first, then total matches, then
/// the older document — best-first, the shape the old `ORDER BY rank` gave.
fn rank<T>(mut rows: Vec<(T, String, usize, usize, i64)>, limit: i64) -> Vec<(T, String)> {
    rows.sort_by(|a, b| b.2.cmp(&a.2).then(b.3.cmp(&a.3)).then(a.4.cmp(&b.4)));
    rows.into_iter()
        .take(limit.max(0) as usize)
        .map(|(entity, snippet, _, _, _)| (entity, snippet))
        .collect()
}

/// The text a person is searched by: name and notes — the two columns the
/// old `people_fts` indexed.
fn person_search_text(p: &Person) -> String {
    format!("{}\n{}", p.name, p.notes)
}

/// The text a meeting is searched by: summary and every field value — the
/// labels are schema furniture, not the person's words.
fn meeting_search_text(m: &Meeting) -> String {
    let mut text = m.summary.clone();
    for field in &m.fields {
        text.push('\n');
        text.push_str(&field.value);
    }
    text
}

/// The text an item is searched by: its text — the old `action_items_fts`
/// indexed the same single column.
fn item_search_text(i: &ActionItem) -> String {
    i.text.clone()
}

fn search_people(store: &Store, terms: &[String], limit: i64) -> Result<Vec<PersonHit>> {
    let mut rows = Vec::new();
    for doc in all_documents(store, crate::db::PEOPLE)? {
        let person = people::doc_to_person(&doc)?;
        // Archived people are skipped, like `people::list`.
        if person.is_archived {
            continue;
        }
        let text = person_search_text(&person);
        // Every string folds once: the joined text for the match check and
        // the fallback, each part for its own counts — the chosen part's
        // pairs feed the snippet and the primary count, so nothing refolds.
        let joined = token_pairs(&text);
        if !text_matches(terms, &joined) {
            continue;
        }
        let part_pairs: Vec<Vec<(String, String)>> =
            [person.name.as_str(), person.notes.as_str()]
                .iter()
                .map(|t| token_pairs(t))
                .collect();
        let snippet_pairs = match snippet_part(terms, &part_pairs) {
            Some(i) => &part_pairs[i],
            None => &joined,
        };
        let snippet = snippet_for(terms, snippet_pairs);
        let primary = match_count(terms, &part_pairs[0]);
        let total = match_count(terms, &joined);
        let id = person.id;
        rows.push((person, snippet, primary, total, id));
    }
    Ok(rank(rows, limit)
        .into_iter()
        .map(|(person, snippet)| PersonHit { person, snippet })
        .collect())
}

fn search_meetings(store: &Store, terms: &[String], limit: i64) -> Result<Vec<MeetingHit>> {
    let mut rows = Vec::new();
    for doc in all_documents(store, crate::db::MEETINGS)? {
        let meeting = meetings::doc_to_meeting(&doc)?;
        let text = meeting_search_text(&meeting);
        let joined = token_pairs(&text);
        if !text_matches(terms, &joined) {
            continue;
        }
        let part_pairs: Vec<Vec<(String, String)>> = std::iter::once(meeting.summary.as_str())
            .chain(meeting.fields.iter().map(|f| f.value.as_str()))
            .map(token_pairs)
            .collect();
        let snippet_pairs = match snippet_part(terms, &part_pairs) {
            Some(i) => &part_pairs[i],
            None => &joined,
        };
        let snippet = snippet_for(terms, snippet_pairs);
        let primary = match_count(terms, &part_pairs[0]);
        let total = match_count(terms, &joined);
        let id = meeting.id;
        rows.push((meeting, snippet, primary, total, id));
    }
    Ok(rank(rows, limit)
        .into_iter()
        .map(|(meeting, snippet)| MeetingHit { meeting, snippet })
        .collect())
}

fn search_items(store: &Store, terms: &[String], limit: i64) -> Result<Vec<ItemHit>> {
    let mut rows = Vec::new();
    for doc in all_documents(store, crate::db::ACTION_ITEMS)? {
        let item = items::doc_to_item(&doc)?;
        let text = item_search_text(&item);
        let joined = token_pairs(&text);
        if !text_matches(terms, &joined) {
            continue;
        }
        let snippet = snippet_for(terms, &joined);
        let primary = match_count(terms, &joined);
        let total = primary;
        let id = item.id;
        rows.push((item, snippet, primary, total, id));
    }
    Ok(rank(rows, limit)
        .into_iter()
        .map(|(item, snippet)| ItemHit { item, snippet })
        .collect())
}

/// Search all three collections with one user query; `limit` caps each section.
pub fn all(store: &Store, query: &str, limit: i64) -> Result<SearchResults> {
    let terms = query_terms(query)?;
    Ok(SearchResults {
        people: search_people(store, &terms, limit)?,
        meetings: search_meetings(store, &terms, limit)?,
        items: search_items(store, &terms, limit)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn query_words_fold_into_prefix_terms() {
        assert_eq!(query_terms("Ada  deck").unwrap(), vec!["ada", "deck"]);
        // Punctuation splits a word into its runs, the way the old tokenizer
        // did; an embedded quote is just a separator now.
        assert_eq!(query_terms("a-b").unwrap(), vec!["a", "b"]);
        assert_eq!(query_terms("a\"b").unwrap(), vec!["a", "b"]);
        // Diacritics fold, so "Müller" finds "muller" and vice versa.
        assert_eq!(query_terms("Müller").unwrap(), vec!["muller"]);
        // A query with no foldable words left is a refusal.
        assert!(matches!(query_terms("   "), Err(TomError::Validation(_))));
        assert!(matches!(query_terms("!!!"), Err(TomError::Validation(_))));
    }

    #[test]
    fn snippets_mark_the_match_window() {
        let terms = vec!["grace".to_string()];
        let snippet = snippet_for(&terms, &token_pairs("Ada Grace Hopper compiled the first compiler"));
        // The mark wraps the token as the document spelled it — the fold is
        // what matched, not what is shown, the way the old FTS5 snippet did.
        assert!(snippet.contains("<mark>Grace</mark>"), "{snippet}");
        // Seven tokens fit the twelve-token budget whole, so the snippet is
        // the whole text with no ellipsis — measured against FTS5 itself,
        // which returned the entire short column.
        assert_eq!(snippet, "Ada <mark>Grace</mark> Hopper compiled the first compiler");
    }

    #[test]
    fn snippets_keep_the_words_before_the_match() {
        let terms = vec!["revenue".to_string()];
        // The UI suite's case, byte for byte: a five-token note with the
        // match third in. The ported window used to anchor at the first
        // match and cut "Talked about the" behind a leading ellipsis; FTS5
        // returned the whole column, and the screen must still show every
        // word of the sentence.
        let snippet = snippet_for(&terms, &token_pairs("Talked about the revenue deck"));
        assert_eq!(snippet, "Talked about the <mark>revenue</mark> deck");
    }

    #[test]
    fn the_snippet_window_follows_the_fts5_shape() {
        let long = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi revenue rho sigma tau upsilon phi chi psi omega";
        let long_pairs = token_pairs(long);
        // Twenty-five tokens, the match at index 16: the window slides to
        // five tokens before the match, cut at both ends.
        let terms = vec!["revenue".to_string()];
        assert_eq!(
            snippet_for(&terms, &long_pairs),
            "…mu nu xi omicron pi <mark>revenue</mark> rho sigma tau upsilon phi chi…"
        );
        // The match at index 11 sits inside the first twelve tokens, so the
        // window stays pinned to the start — cut after, not before.
        let terms = vec!["mu".to_string()];
        assert_eq!(
            snippet_for(&terms, &long_pairs),
            "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda <mark>mu</mark>…"
        );
        // A match at the text's end clamps the window to the last twelve.
        let terms = vec!["omega".to_string()];
        assert_eq!(
            snippet_for(&terms, &long_pairs),
            "…xi omicron pi revenue rho sigma tau upsilon phi chi psi <mark>omega</mark>"
        );
    }

    #[test]
    fn a_diakritic_token_keeps_its_spelling_in_the_snippet() {
        let terms = vec!["muller".to_string()];
        // "Müller" folds to "muller" and matches — and the snippet writes
        // the umlaut back, as the document spelled it.
        let snippet = snippet_for(&terms, &token_pairs("Müller von Koningen"));
        assert!(snippet.contains("<mark>Müller</mark>"), "{snippet}");
    }
}