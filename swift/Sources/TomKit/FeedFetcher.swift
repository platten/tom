import Foundation

// The port of the old fetcher. HTTP lives here, not in Rust, for the
// same reason it lived in the old app: every bridge method is synchronous, and a
// blocking request inside the core would sit on the caller's thread (the main
// actor, in the app's case). Parsing and persistence stay in `sync_feed`.

/// Outcome of fetching one URL feed: fresh ICS text plus the etag the server
/// offered for next time, or "not modified" against the stored etag.
public enum FeedFetch: Sendable, Equatable {
    case fresh(text: String, etag: String?)
    case notModified
}

/// A non-success HTTP status from a feed URL. The sentence is the old app's own
/// verbatim — it reaches the feed-problem card and the one-line report — and
/// `CustomStringConvertible` is what makes `"\(error)"` print exactly that.
public struct FeedFetchError: Error, CustomStringConvertible, Sendable {
    public let url: String
    public let status: Int

    public init(url: String, status: Int) {
        self.url = url
        self.status = status
    }

    public var description: String { "feed \(url) responded with HTTP \(status)" }
}

/// The slice of `URLSession` the fetcher uses, so tests can answer with canned
/// responses instead of the network — the old `MockClient` pattern, one method.
/// `URLSession` already satisfies it.
public protocol FeedHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: FeedHTTPClient {}

/// What `FeedRefresher` talks to, so the refresher's tests can drive outcomes
/// with a fake while the app uses the real `FeedFetcher`.
public protocol FeedFetching: Sendable {
    func fetch(url: String, etag: String?) async throws -> FeedFetch
}

/// Redirects `url`'s *origin* to `base` — scheme, host and port from the base,
/// path and query untouched — so a debug launch can point every stored feed at a
/// loopback server without rewriting the feeds themselves. A nil (or unusable)
/// base changes nothing: this is the identity, not a validation.
func rewrite(_ url: URL, base: String?) -> URL {
    guard let base, let destination = URL(string: base), destination.host != nil,
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else {
        return url
    }
    // Going through `URLComponents(url:)` instead of rebuilding keeps the
    // path+query exactly as stored — percent-encoding included.
    components.scheme = destination.scheme
    components.host = destination.host
    components.port = destination.port
    return components.url ?? url
}

/// GETs one feed URL and says what came back.
public struct FeedFetcher: FeedFetching {
    private let client: any FeedHTTPClient

    public init(client: any FeedHTTPClient = URLSession.shared) {
        self.client = client
    }

    /// GETs `url`, sending `If-None-Match: etag` when the feed has one stored.
    public func fetch(url: String, etag: String?) async throws -> FeedFetch {
        // The old app let `Uri.parse` and the http client reject a source that cannot
        // be requested; here the two failure shapes (an unparseable string, and
        // a URL no transport speaks) get one honest sentence up front.
        guard let validated = URL(string: url), validated.scheme == "http" || validated.scheme == "https" else {
            throw TomError(message: "feed \(url) is not a valid URL")
        }
        // A debug launch under a UI test redirects the validated origin to its
        // loopback server before anything is requested; with no hook set the
        // origin survives untouched (production builds have no hook at all).
        #if DEBUG
        let destination = rewrite(validated, base: TestHooks.feedBase)
        #else
        let destination = validated
        #endif
        var request = URLRequest(url: destination)
        request.httpMethod = "GET"
        // Feed fetching never rides a response cache: `URLSession.shared`'s
        // cache folds the server's 304 into a synthesized 200 built from the
        // body it stored, so the revalidation answer never arrives and "up to
        // date" becomes a pointless re-sync. The fetcher does its own
        // revalidation with the stored etag; the cache would only get in its
        // way. The old app's http client kept no cache, so this line is the port's
        // one added decision — pinned by the real-server test.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (body, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TomError(message: "feed \(url) did not answer over HTTP")
        }
        if http.statusCode == 304 {
            return .notModified
        }
        guard (200...299).contains(http.statusCode) else {
            throw FeedFetchError(url: url, status: http.statusCode)
        }
        // Not a charset-honouring decode: ICS is UTF-8 (RFC 5545), so the bytes
        // are decoded as UTF-8 and anything else is an error, not a latin1
        // surprise — the same rule `res.bodyBytes` + `utf8.decode` enforced.
        guard let text = String(data: body, encoding: .utf8) else {
            throw TomError(message: "feed \(url) returned bytes that are not valid UTF-8")
        }
        return .fresh(text: text, etag: http.value(forHTTPHeaderField: "ETag"))
    }
}
