import XCTest

@testable import TomKit

/// The grammar the core's FTS snippets carry (each `snippet` field wraps its
/// hit words in `<mark>…</mark>`, Domain.swift's comment): the search screen
/// shows the hit words with the markers GONE from the words and the hit bolded
/// — the old app's `_snippet` did the same split. These tests pin the split itself;
/// the view that renders it is Task 13's SearchView.
final class SnippetTests: XCTestCase {
    func testPlainTextIsOnePlainSegment() {
        XCTAssertEqual(
            Snippet.segments("no marks here"),
            [SnippetSegment(text: "no marks here", hit: false)]
        )
    }

    func testOneHitSplitsIntoThreeSegments() {
        XCTAssertEqual(
            Snippet.segments("Talked about the <mark>revenue</mark> deck"),
            [
                SnippetSegment(text: "Talked about the ", hit: false),
                SnippetSegment(text: "revenue", hit: true),
                SnippetSegment(text: " deck", hit: false),
            ]
        )
    }

    func testLeadingAndTrailingHitsGrowNoEmptySiblings() {
        XCTAssertEqual(
            Snippet.segments("<mark>revenue</mark> deck"),
            [
                SnippetSegment(text: "revenue", hit: true),
                SnippetSegment(text: " deck", hit: false),
            ]
        )
        XCTAssertEqual(
            Snippet.segments("the <mark>revenue</mark>"),
            [
                SnippetSegment(text: "the ", hit: false),
                SnippetSegment(text: "revenue", hit: true),
            ]
        )
    }

    func testTwoHitsKeepTheirOrder() {
        XCTAssertEqual(
            Snippet.segments("<mark>Review</mark> revenue <mark>deck</mark>"),
            [
                SnippetSegment(text: "Review", hit: true),
                SnippetSegment(text: " revenue ", hit: false),
                SnippetSegment(text: "deck", hit: true),
            ]
        )
    }

    func testEmptyStringIsOneEmptyPlainSegment() {
        XCTAssertEqual(Snippet.segments(""), [SnippetSegment(text: "", hit: false)])
    }

    func testUnclosedMarkStaysLiteralPlainText() {
        // Half a marker is content, not a boundary: an open tag with no close
        // leaves the rest of the string — marker characters and all — plain
        // words, the simplest honest reading of a wire that should not have
        // sent it.
        XCTAssertEqual(
            Snippet.segments("saying <mark>more"),
            [SnippetSegment(text: "saying <mark>more", hit: false)]
        )
    }
}
