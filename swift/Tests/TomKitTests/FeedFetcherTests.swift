import Foundation
import XCTest

@testable import TomKit

/// Answers `data(for:)` from canned fields and remembers the last request, so
/// the header the fetcher *sent* is as assertable as the outcome it *returned*
/// — the `MockClient` role from `feed_fetch_test.dart`.
actor StubHTTPClient: FeedHTTPClient {
    private var statusCode = 200
    private var headers: [String: String] = [:]
    private var body = Data()
    private var plainResponse = false
    private(set) var lastRequest: URLRequest?

    func respond(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = status
        self.headers = headers
        self.body = body
        self.plainResponse = false
    }

    /// A response that is not an `HTTPURLResponse` at all — only a custom
    /// client could hand the fetcher one of those.
    func answerWithoutHTTP() {
        plainResponse = true
    }

    func request() -> URLRequest? { lastRequest }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lastRequest = request
        if plainResponse {
            // This SDK's initializer is non-optional; no `!` to write.
            let response = URLResponse(
                url: request.url!,
                mimeType: nil,
                expectedContentLength: body.count,
                textEncodingName: nil
            )
            return (body, response)
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, response)
    }
}

/// The port of `feed_fetch_test.dart`'s URL-side cases. No dylib involved: the
/// fetcher talks to the stub, never to Rust.
final class FeedFetcherTests: XCTestCase {
    private static let feedURL = "https://cal.example/a.ics"

    private static func doc() -> String {
        icsDoc(
            uid: "a@feed",
            summary: "1:1 with Ada",
            start: utcDate(year: 2027, month: 6, day: 1, hour: 14)
        )
    }

    func testEtagIsSentOnlyWhenStored() async throws {
        let stub = StubHTTPClient()
        await stub.respond(status: 200, body: Data(Self.doc().utf8))
        let fetcher = FeedFetcher(client: stub)

        _ = try await fetcher.fetch(url: Self.feedURL, etag: nil)
        // `await` before `XCTUnwrap`: its autoclosure does not suspend.
        let sent = await stub.request()
        let first = try XCTUnwrap(sent)
        XCTAssertEqual(first.httpMethod, "GET")
        XCTAssertEqual(first.url?.absoluteString, Self.feedURL)
        XCTAssertNil(first.value(forHTTPHeaderField: "If-None-Match"))

        _ = try await fetcher.fetch(url: Self.feedURL, etag: "\"v1\"")
        let sentAgain = await stub.request()
        let second = try XCTUnwrap(sentAgain)
        // Verbatim, quotes and all: the stored etag is what the server wrote.
        XCTAssertEqual(second.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
    }

    /// 304 is checked before the body is even looked at — which is what lets a
    /// body of undecodable bytes still answer "up to date".
    func testNotModifiedShortCircuitsBeforeDecoding() async throws {
        let stub = StubHTTPClient()
        await stub.respond(status: 304, body: Data([0xFF]))
        let fetcher = FeedFetcher(client: stub)
        let result = try await fetcher.fetch(url: Self.feedURL, etag: "\"v1\"")
        XCTAssertEqual(result, .notModified)
    }

    func testFailureSentenceIsTheDartOneVerbatim() async throws {
        let stub = StubHTTPClient()
        await stub.respond(status: 500)
        let fetcher = FeedFetcher(client: stub)
        do {
            _ = try await fetcher.fetch(url: Self.feedURL, etag: nil)
            XCTFail("a 500 must not come back as a result")
        } catch let error as FeedFetchError {
            XCTAssertEqual(error.url, Self.feedURL)
            XCTAssertEqual(error.status, 500)
            // What the feed-problem card and the one-line report print.
            XCTAssertEqual("\(error)", "feed https://cal.example/a.ics responded with HTTP 500")
        }
    }

    func testNonUTF8BytesAreRefused() async throws {
        let stub = StubHTTPClient()
        await stub.respond(status: 200, body: Data([0xFF, 0xFE, 0xFF]))
        let fetcher = FeedFetcher(client: stub)
        do {
            _ = try await fetcher.fetch(url: Self.feedURL, etag: nil)
            XCTFail("undecodable bytes must not come back as text")
        } catch let error as TomError {
            XCTAssertTrue(
                error.message.contains("not valid UTF-8"),
                "unexpected message: \(error.message)"
            )
        }
    }

    func testFreshTextCarriesWhatTheServerOffered() async throws {
        let stub = StubHTTPClient()
        let doc = Self.doc()
        let fetcher = FeedFetcher(client: stub)

        await stub.respond(status: 200, body: Data(doc.utf8))
        let without = try await fetcher.fetch(url: Self.feedURL, etag: nil)
        XCTAssertEqual(without, .fresh(text: doc, etag: nil))

        await stub.respond(status: 200, headers: ["ETag": "\"v1\""], body: Data(doc.utf8))
        let with = try await fetcher.fetch(url: Self.feedURL, etag: nil)
        XCTAssertEqual(with, .fresh(text: doc, etag: "\"v1\""))
    }

    func testSourceThatCannotBeRequestedIsRefused() async throws {
        let stub = StubHTTPClient()
        let fetcher = FeedFetcher(client: stub)
        do {
            _ = try await fetcher.fetch(url: "cal.example/a.ics", etag: nil)
            XCTFail("no scheme must not reach the client")
        } catch let error as TomError {
            XCTAssertEqual(error.message, "feed cal.example/a.ics is not a valid URL")
        }
        // The stub was never asked — a bad source fails before any request.
        let request = await stub.request()
        XCTAssertNil(request)
    }

    func testNonHTTPResponseIsRefused() async throws {
        let stub = StubHTTPClient()
        await stub.answerWithoutHTTP()
        let fetcher = FeedFetcher(client: stub)
        do {
            _ = try await fetcher.fetch(url: Self.feedURL, etag: nil)
            XCTFail("a non-HTTP response must not come back as a result")
        } catch let error as TomError {
            XCTAssertEqual(error.message, "feed https://cal.example/a.ics did not answer over HTTP")
        }
    }
}
