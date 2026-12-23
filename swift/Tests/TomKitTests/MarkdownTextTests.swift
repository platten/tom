import XCTest

@testable import TomKitUI

/// The viewer's link allowlist: only `http`, `https`, and `mailto` stay
/// clickable; every other scheme degrades to its label as plain text — the
/// words survive, the scheme never becomes a target.
final class MarkdownTextTests: XCTestCase {
    /// The parsed inline with the allowlist applied, answered as the links
    /// that survive — the fact the rule turns on.
    private func survivingLinks(in markdown: String) -> [URL?] {
        let parsed = try! AttributedString(markdown: markdown)
        return MarkdownText.allowlistedLinks(in: parsed).runs.map(\.link)
    }

    func testAllowedSchemesStayClickable() {
        XCTAssertEqual(
            survivingLinks(in: "[ok](https://x.com)").compactMap { $0?.scheme?.lowercased() },
            ["https"])
        XCTAssertEqual(
            survivingLinks(in: "[ok](http://x.com)").compactMap { $0?.scheme?.lowercased() },
            ["http"])
        XCTAssertEqual(
            survivingLinks(in: "[ok](mailto:a@b.c)").compactMap { $0?.scheme?.lowercased() },
            ["mailto"])
        // The scheme check is case-insensitive.
        XCTAssertEqual(
            survivingLinks(in: "[ok](HTTPS://x.com)").compactMap { $0?.scheme?.lowercased() },
            ["https"])
    }

    func testDisallowedSchemesDegradeToPlainLabels() {
        // The schemes a note must never carry as a target — and a schemeless
        // target, which is not in the allowlist either.
        for markdown in [
            "[bad](javascript:alert(1))",
            "[bad](data:text/html,x)",
            "[bad](file:///etc/passwd)",
            "[bad](notes/other)",
        ] {
            XCTAssertTrue(
                survivingLinks(in: markdown).allSatisfy { $0 == nil },
                "\(markdown) kept a link the allowlist refuses")
        }
        // The label's words survive the degradation.
        let parsed = try! AttributedString(markdown: "[bad](javascript:alert(1))")
        XCTAssertEqual(
            String(MarkdownText.allowlistedLinks(in: parsed).characters), "bad")
    }

    func testPlainTextIsUntouched() {
        let parsed = try! AttributedString(markdown: "just **words**")
        let result = MarkdownText.allowlistedLinks(in: parsed)
        XCTAssertEqual(String(result.characters), "just words")
        XCTAssertTrue(result.runs.allSatisfy { $0.link == nil })
    }
}
