import Foundation

// HTTP lives here, not in Rust: every bridge method is synchronous, and a
// blocking request inside the core would sit on the caller's thread (the main
// actor, in the app's case). Parsing and persistence stay in `sync_feed`.

/// Outcome of fetching one URL feed: fresh ICS text plus the etag the server
/// offered for next time, or "not modified" against the stored etag.
public enum FeedFetch: Sendable, Equatable {
    case fresh(text: String, etag: String?)
    case notModified
}

/// A non-success HTTP status from a feed URL. The sentence is long-standing
/// tested prose — it reaches the feed-problem card and the one-line report —
/// and `CustomStringConvertible` is what makes `"\(error)"` print exactly
/// that.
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
/// responses instead of the network — one method.
/// `URLSession` already satisfies it.
public protocol FeedHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: FeedHTTPClient {}

/// The hard cap on one feed body, in bytes: an ICS document is a calendar,
/// not a file system — years of a busy 1:1 feed still fit comfortably. The
/// production client enforces it chunk by chunk and cancels the download the
/// moment a body crosses it; the fetcher re-checks whatever it is handed, so
/// no client — stubbed or real — lands an unbounded body in memory. ICS is
/// UTF-8 (RFC 5545), so the raw byte count is the decoded byte count.
extension FeedFetcher {
    public static let maxBodyBytes = 10 * 1024 * 1024

    /// The refusal an oversized body gets, from either enforcement point —
    /// one sentence, so the feed-problem card reads the same fact however the
    /// cap caught it.
    public static func bodyCapSentence(url: String) -> String {
        "feed \(url) body exceeds the \(maxBodyBytes / (1024 * 1024)) MB cap — the response was cancelled"
    }
}

/// The production feed client: a URLSession of its own whose delegate
/// collects each body chunk by chunk against the fetcher's cap — a body
/// that crosses the cap cancels its task mid-download instead of being
/// buffered whole, and the answer is the cap's refusal. `URLSession.shared`
/// cannot answer this shape (its delegate is not ours to set per task), so
/// the feed client carries its own session; feeds are fetched on a schedule,
/// not in a burst, so connection reuse is not worth the shared pool.
/// `@unchecked Sendable` records the lock discipline: every field read or
/// write on the delegate happens under its `lock`.
public final class CappedFeedClient: FeedHTTPClient, @unchecked Sendable {
    private let session: URLSession
    private let collector: BodyCollector

    public init(maxBodyBytes: Int = FeedFetcher.maxBodyBytes) {
        let collector = BodyCollector(maxBodyBytes: maxBodyBytes)
        self.collector = collector
        self.session = URLSession(
            configuration: .default, delegate: collector, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request)
            collector.register(
                taskIdentifier: task.taskIdentifier,
                url: request.url?.absoluteString ?? "",
                completion: { continuation.resume(with: $0) }
            )
            task.resume()
        }
    }

    /// The per-task collection: the response is kept when it lands, body
    /// chunks accumulate against the cap, and a chunk that would cross it
    /// cancels the task and answers the cap's refusal. Every field is touched
    /// under `lock` — the delegate callbacks arrive on the session's queue.
    final class BodyCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct Entry {
            let url: String
            let completion: @Sendable (Result<(Data, URLResponse), any Error>) -> Void
            var response: URLResponse?
            var body = Data()
            var capped = false
        }

        private let lock = NSLock()
        private var entries: [Int: Entry] = [:]
        let maxBodyBytes: Int

        init(maxBodyBytes: Int) {
            self.maxBodyBytes = maxBodyBytes
        }

        func register(
            taskIdentifier: Int,
            url: String,
            completion: @escaping @Sendable (Result<(Data, URLResponse), any Error>) -> Void
        ) {
            lock.lock()
            entries[taskIdentifier] = Entry(url: url, completion: completion)
            lock.unlock()
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            lock.lock()
            entries[dataTask.taskIdentifier]?.response = response
            lock.unlock()
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard var entry = entries[dataTask.taskIdentifier] else {
                lock.unlock()
                return
            }
            if entry.body.count + data.count > maxBodyBytes {
                entry.capped = true
                entries[dataTask.taskIdentifier] = entry
                lock.unlock()
                // The download stops here: the cap is a hard ceiling, and a
                // task allowed to finish would buffer the whole body before
                // anyone could refuse it.
                dataTask.cancel()
                return
            }
            entry.body.append(data)
            entries[dataTask.taskIdentifier] = entry
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            lock.lock()
            guard let entry = entries.removeValue(forKey: task.taskIdentifier) else {
                lock.unlock()
                return
            }
            lock.unlock()
            if entry.capped {
                entry.completion(.failure(TomError(message: FeedFetcher.bodyCapSentence(url: entry.url))))
            } else if let error {
                entry.completion(.failure(error))
            } else if let response = entry.response {
                entry.completion(.success((entry.body, response)))
            } else {
                entry.completion(.failure(TomError(message: "feed \(entry.url) did not answer")))
            }
        }
    }
}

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

    public init(client: any FeedHTTPClient = CappedFeedClient()) {
        self.client = client
    }

    /// GETs `url`, sending `If-None-Match: etag` when the feed has one stored.
    public func fetch(url: String, etag: String?) async throws -> FeedFetch {
        // A source that cannot be requested is refused before any transport
        // runs: the two failure shapes (an unparseable string, and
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
        // way. The opt-out is deliberate — pinned by the real-server test.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (body, response) = try await client.data(for: request)
        // The cap the production client enforces mid-download, re-checked
        // here on whatever it is handed: no client — stubbed or real —
        // lands an unbounded body in the fetcher.
        guard body.count <= Self.maxBodyBytes else {
            throw TomError(message: Self.bodyCapSentence(url: url))
        }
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
        // surprise.
        guard let text = String(data: body, encoding: .utf8) else {
            throw TomError(message: "feed \(url) returned bytes that are not valid UTF-8")
        }
        return .fresh(text: text, etag: http.value(forHTTPHeaderField: "ETag"))
    }
}
