import Foundation
import XCTest

@testable import TomKit

/// Answers `data(for:)` from canned fields and remembers the last request, so
/// the header the fetcher *sent* is as assertable as the outcome it *returned*
/// — the `MockClient` role from the old fetch suite.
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

/// The port of the old fetch suite's URL-side cases. No dylib involved: the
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

    func testFailureSentenceIsThePortedOneVerbatim() async throws {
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

    /// The cap's second enforcement point: whatever client answers, a body
    /// over the cap never becomes text — the fetcher re-checks what it is
    /// handed, and the refusal is the cap's one sentence.
    func testAnOversizedBodyIsRefusedByTheFetchersOwnCheck() async throws {
        let stub = StubHTTPClient()
        await stub.respond(
            status: 200, body: Data(repeating: 0x41, count: FeedFetcher.maxBodyBytes + 1))
        let fetcher = FeedFetcher(client: stub)
        do {
            _ = try await fetcher.fetch(url: Self.feedURL, etag: nil)
            XCTFail("an oversized body must not come back as text")
        } catch let error as TomError {
            XCTAssertEqual(error.message, FeedFetcher.bodyCapSentence(url: Self.feedURL))
        }
    }

    /// The cap's first enforcement point, end to end against the real
    /// listener: the production client's delegate counts body chunks against
    /// the cap and cancels the download the moment it is crossed — the fetch
    /// answers the cap's refusal instead of an unbounded body. The DEFAULT
    /// client on purpose — the cap lives in the production client.
    func testTheCappedClientCancelsAnOversizedDownload() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetch-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A body over the cap: the spec carries it as a string, and the
        // listener serves it whole — the client must stop it mid-download.
        let body = String(repeating: "x", count: FeedFetcher.maxBodyBytes + 1024)
        let spec: [String: Any] = ["paths": ["/huge.ics": ["body": body]]]
        let specJSON = String(
            data: try JSONSerialization.data(withJSONObject: spec), encoding: .utf8)!
        _ = try TestFeedServer.start(specJSON: specJSON, directory: directory)
        let port = try String(
            contentsOf: directory.appendingPathComponent(TestFeedServer.portFileName),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let fetcher = FeedFetcher()
        do {
            _ = try await fetcher.fetch(url: "http://127.0.0.1:\(port)/huge.ics", etag: nil)
            XCTFail("an oversized body must not come back as text")
        } catch let error as TomError {
            XCTAssertTrue(error.message.contains("cap"), error.message)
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

    /// The revalidation answer must be *heard*. This is the one fetcher test
    /// against a real server, because the bug it pins lives in what the real
    /// `URLSession.shared` does with a response it stored: when the conditional
    /// GET comes back 304, the shared response cache synthesizes a 200 from the
    /// body it kept, and no stub can show that — the old app's http client kept no
    /// cache, so the port had to say this out loud. The production change it
    /// names: dropping the request's cache policy (or handing the default a
    /// caching client again) turns "up to date" back into a pointless re-sync.
    func testConditionalRefetchAgainstTheRealServerAnswersNotModified() async throws {
        let doc = Self.doc()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetch-revalidation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let spec: [String: Any] = ["paths": ["/feed.ics": ["body": doc, "etag": "\"v2\""]]]
        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec), encoding: .utf8)!
        // `start` blocks until the listener reports its port and writes the
        // port file; the static keeps the listener alive for the process.
        _ = try TestFeedServer.start(specJSON: specJSON, directory: directory)
        let port = try String(
            contentsOf: directory.appendingPathComponent(TestFeedServer.portFileName),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let url = "http://127.0.0.1:\(port)/feed.ics"
        // The DEFAULT client on purpose — the defect lives in what it brings.
        let fetcher = FeedFetcher()

        let first = try await fetcher.fetch(url: url, etag: nil)
        XCTAssertEqual(first, .fresh(text: doc, etag: "\"v2\""))

        let second = try await fetcher.fetch(url: url, etag: "\"v2\"")
        XCTAssertEqual(
            second, .notModified,
            "the server answered 304 and the fetcher heard a fresh body — a stored response hid the revalidation"
        )
    }

    /// A delayed answer holds the *reply* while the *record* stays immediate —
    /// the knob that lets a UI test press a second refresh while the first
    /// pass is still in flight. The seen-file line is what a UI test reads to
    /// know a fetch has started, so it must land before the held reply, not
    /// with it; the delay must then actually hold, or the busy wording is
    /// only a race. The production change it names: dropping the `delayMs`
    /// parse (or sending the reply before recording) makes "already fetching"
    /// unreachable from a launched test — the pass finishes before a second
    /// press can arrive.
    func testDelayedPathHoldsTheReplyAndRecordsTheRequestAtOnce() async throws {
        let doc = Self.doc()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetch-delay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let spec: [String: Any] = ["paths": [
            "/slow.ics": ["body": doc, "etag": "\"v9\"", "delayMs": 700],
            "/quick.ics": ["body": doc, "etag": "\"v9\""],
        ]]
        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec), encoding: .utf8)!
        _ = try TestFeedServer.start(specJSON: specJSON, directory: directory)
        let port = try String(
            contentsOf: directory.appendingPathComponent(TestFeedServer.portFileName),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let seenFile = directory.appendingPathComponent(TestFeedServer.seenFileName)
        // The real client and the real listener: the delay lives on the
        // socket, so a stub would answer the wrong question.
        let fetcher = FeedFetcher()
        let slowURL = "http://127.0.0.1:\(port)/slow.ics"

        // `async let` starts the fetch concurrently and lets this method poll
        // the seen file while the reply is still held — the in-flight window
        // the UI beats press into.
        let start = Date()
        async let slow = fetcher.fetch(url: slowURL, etag: nil)
        var recordDate: Date?
        let recordDeadline = Date().addingTimeInterval(0.7)
        while Date() < recordDeadline {
            if let text = try? String(contentsOf: seenFile, encoding: .utf8),
               text.contains("/slow.ics") {
                recordDate = Date()
                break
            }
            usleep(10_000)
        }
        let slowResult = try await slow
        let slowElapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(slowResult, .fresh(text: doc, etag: "\"v9\""))
        XCTAssertNotNil(
            recordDate,
            "the request never appeared in the seen file while its reply was held — the record waited for the delay, which leaves a UI test no in-flight window to press into"
        )
        XCTAssertGreaterThanOrEqual(
            slowElapsed, 0.7,
            "delayMs never held the reply — the answer came back as if the key were absent, and a second refresh would race a pass that already finished"
        )

        // The control: a path naming no delay answers without one. The
        // ceiling is the delay's own size — a loopback fetch that takes that
        // long without being told to wait is the machine, not the server,
        // and the floor above would have caught the same thing anyway.
        let quickStart = Date()
        let quick = try await fetcher.fetch(url: "http://127.0.0.1:\(port)/quick.ics", etag: nil)
        XCTAssertEqual(quick, .fresh(text: doc, etag: "\"v9\""))
        XCTAssertLessThan(
            Date().timeIntervalSince(quickStart), 0.7,
            "a path with no delayMs answered as if it carried one"
        )
    }
}
