import XCTest

// Port of the old search-flow suite's beats — search a word, see the
// three kinds come back, drill one through to the person, and back out to a
// search that still holds its words — plus the `commands_test` ⌘F line that
// "again it only takes the caret". The old app drove the field through widget
// callbacks and pushed routes; this port launches *into* search through
// `TOM_TEST_SECTION`, because no detail-side focus ever lands after a
// programmatic split navigation on this machine (the Task 10 spike rulings)
// while a launch-time grant does (the DueView row's precedent): the section
// seam is the only channel that gives `enter` its focused field here.
//
// "Still mounted" ports as state-on-model: the old app's search screen lived under
// the pushed person route, so backing out showed the same query and results;
// the native switch unmounts the screen, and the query coming back from the
// model re-renders the same thing. The retype-after-navigation beat cannot
// run (post-navigation focus is the refused channel), so the caret beat
// runs from its own fresh launch and pins what IS observable: the leaf click
// keeps the words, keeps the results, does not move the section, and the
// field still takes typing — the focused wait `enter` rides is the caret.
//
// Ids are deterministic under this one seed: person 1, meeting 1, item 1
// (autoincrement). Identifier literals at the call sites, as everywhere here.

@MainActor
final class SearchFlowTests: XCTestCase {
    /// Serializes a seed document, as in `RecordingFlowTests`.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// The fixture all three cases launch on: one word — "revenue" — that
    /// lives in a person's notes, a meeting's notes, and an item's text, so
    /// one query answers all three kinds. (people_fts indexes name and notes
    /// only, so the word has to be in the notes to make a person hit.)
    private func searchSeed() throws -> String {
        try seed([
            "people": [[
                "name": "Alice", "cadence": "weekly", "anchorDaysAgo": 30,
                "notes": "Follows the revenue pipeline",
            ]],
            "meetings": [[
                "person": "Alice", "occurredDaysAgo": 9, "summary": "Coffee chat",
                "notes": "Talked about the revenue deck",
                "items": [["text": "Review revenue deck"]],
            ]],
        ])
    }

    /// The whole ported flow: type the word, read the three groups and the
    /// snippets with their `<mark>` markers gone, drill the meeting hit to
    /// the person it belongs to, and back out to a search that still shows
    /// the same result list.
    func testSearchHitsAndDrillsThrough() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "search-flow"),
            seed: try searchSeed(),
            section: "search"
        )
        defer { app.terminate() }

        // The field is the screen's first stop and holds real focus at the
        // first frame — the old app's autofocus ported as the onAppear grant.
        try TomAppSession.wait(app, identifier: "query")
        try TomAppSession.enter(app, "revenue", identifier: "query")

        // Three groups, each header only because its group is non-empty.
        XCTAssertTrue(
            TomAppSession.textElement(app, "People").waitForExistence(timeout: 10),
            "search never drew the people group"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Meetings").exists,
            "search never drew the meetings group"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Action items").exists,
            "search never drew the items group"
        )

        // The meeting row keeps its summary, and both snippet lines show the
        // hit words with the markers GONE: "Talked about the revenue deck"
        // and "Review revenue deck" — two elements carrying the phrase,
        // The old app's count of two.
        XCTAssertTrue(TomAppSession.textElement(app, "Coffee chat").exists)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Talked about the revenue deck").exists,
            "the meeting snippet kept its markers or lost its words"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Review revenue deck").exists,
            "the item line never carried its words"
        )
        // The item subtitle is the old app's search wording: status, pinned, person.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "person 1").exists,
            "the item line never named its person"
        )

        // Drill the meeting hit: the walk stops at it, and firing it is the
        // row's own Return code — the person detail opens on Alice with the
        // meeting's item still standing open there.
        try TomAppSession.focus(app, identifier: "search-hit-meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForExistence(timeout: 10),
            "the meeting hit never opened its person"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Review revenue deck").exists,
            "the person detail never listed the meeting's open item"
        )

        // Back out to the people list, then re-open search through the REAL
        // menu leaf — and the old result list is still on screen. The old app got
        // this from a screen that stayed mounted under the pushed route; the
        // native port gets it from the query and results living on the model.
        try TomAppSession.focus(app, identifier: "person-back", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "people").waitForExistence(timeout: 10),
            "the back arrow never reached the people list"
        )
        try TomAppSession.menu(app, "View", "Search…")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Coffee chat").waitForExistence(timeout: 10),
            "re-opening search did not return to the old results"
        )
    }

    /// The old app's no-match beat, on its own fresh launch: a word nothing says
    /// answers with the sentence, raw query and all.
    func testSearchNoMatchFromAFreshLaunch() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "search-miss"),
            seed: try searchSeed(),
            section: "search"
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "query")
        try TomAppSession.enter(app, "zzz-miss", identifier: "query")
        XCTAssertTrue(
            TomAppSession.textElement(app, "No matches for \"zzz-miss\".")
                .waitForExistence(timeout: 10),
            "a word nothing remembers did not answer with the no-match line"
        )
    }

    /// The ⌘F "again it only takes the caret" port, re-shaped for a query
    /// that lives on the model: what IS observable is that the leaf click
    /// while search is open keeps every word and every result, leaves the
    /// section where it was, and leaves the field ready to type — the
    /// focused wait this `enter` rides is the caret being taken.
    func testSearchAgainTakesOnlyTheCaret() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "search-caret"),
            seed: try searchSeed(),
            section: "search"
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "query")
        try TomAppSession.enter(app, "revenue", identifier: "query")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Meetings").waitForExistence(timeout: 10),
            "the first search never drew its results"
        )

        // Search is already open; the command now runs SearchView's own
        // claim — a refocus request, not a re-navigation.
        try TomAppSession.menu(app, "View", "Search…")
        XCTAssertEqual(TomAppSession.text(app, identifier: "query"), "revenue")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Meetings").exists,
            "the leaf click moved the section or dropped the results"
        )

        // And the caret is where it was: typing appends, and the whole
        // string now reads "revenue deck".
        try TomAppSession.enter(app, " deck", identifier: "query")
        XCTAssertEqual(TomAppSession.text(app, identifier: "query"), "revenue deck")
    }
}
