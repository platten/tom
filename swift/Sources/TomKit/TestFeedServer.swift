import Foundation
import Network

#if DEBUG

// The canned HTTP server behind `TestHooks.feedSpec`, hosted by the APP under
// test rather than by the test process — the ledger's Task 14 ruling. The
// XCUITest runner is sandboxed WITHOUT `com.apple.security.network.server`
// (its entitlements are synthesized by Xcode onto the outer runner app, and a
// test target's own code-sign settings reach only the `.xctest` bundle
// inside), so `bind` in a test process fails with `Operation not permitted`.
// TOM's debug profile has carried the key since the project template and its
// release profile does not carry it, so this listener can only ever answer a
// DEBUG launch that names a spec: the shipping app cannot hear a port.
//
// What crosses the socket is unchanged by the relocation, which is the point.
// `FeedFetcher`'s DEBUG origin rewrite aims the STORED `https://` feed at this
// listener with path and query intact, and the conditional rule stays the
// server's own logic — 304 exactly when the request's `If-None-Match` equals
// the ETag it offered, never a scripted flag. Each request is appended as a
// JSON line to the seen file inside the scratch database directory, which the
// runner can read (its sandbox carries an absolute-path read-only exception
// for the whole filesystem): the test still reads its tokens from the other
// end of the socket, parsed off the wire bytes, as the old app read them from a mock
// client inside its own process.

/// A canned answer for one path.
enum FeedReply: Sendable {
    /// Answers 200 with this body and ETag while the request's If-None-Match
    /// does not equal the ETag; 304 while it does. A nil ETag answers 200
    /// unconditionally and offers none.
    case conditional(body: String, etag: String?)
    /// Always answers this status with a short body.
    case failure(status: Int, body: String)
    /// The heal shape — the port of the old app's fake fetcher flipping
    /// `aIsBroken = false` mid-test: the first `failuresRemaining[path]`
    /// requests (counted and decremented under the server's lock) answer
    /// this status with an empty body, and every later request answers the
    /// conditional pair. The failure counts live apart from this value
    /// because a reply is immutable data while the count is moving state.
    case recovering(status: Int, body: String, etag: String?)
}

/// The launch document could not be honoured, or the listener never came up.
public enum TestFeedServerError: Error, CustomStringConvertible {
    case spec(String)
    case notReady

    public var description: String {
        switch self {
        case .spec(let detail): "the test feed spec is unusable: \(detail)"
        case .notReady: "the test feed server never reported a port"
        }
    }
}

/// `@unchecked Sendable` records the lock discipline: every field read or
/// write happens under `lock`. The listener, the seen file, and the port file
/// live for the whole life of the debug launch — nothing cancels them, and
/// the process is short by construction.
public final class TestFeedServer: @unchecked Sendable {
    /// File names inside the scratch database directory. The port file is the
    /// rewrite's answer (`TestHooks.feedBase` reads it); the seen file is the
    /// test's. Literals at the reader's call sites follow the session's
    /// locator discipline; these two are product-side names of the same pair.
    public static let portFileName = "feed-port"
    public static let seenFileName = "feed-seen.jsonl"

    /// Held for the process's life — a deallocated listener stops answering
    /// mid-test, which would be a flake with no author.
    nonisolated(unsafe) private static var shared: TestFeedServer?

    private let listener: NWListener
    private let queue = DispatchQueue(label: "tom.test-feed-server")
    private let replies: [String: FeedReply]
    /// The failures still owed per `.recovering` path — mutated under `lock`
    /// as requests arrive, which is why it is not folded into the reply.
    private var failuresRemaining: [String: Int] = [:]
    /// Milliseconds each path holds its reply before sending it. Parsed once
    /// with the spec and never mutated, so it sits as a `let` beside
    /// `replies` and not as moving state beside `failuresRemaining`. The
    /// record happens before the hold, so the seen file shows an in-flight
    /// fetch instantly while the socket keeps the answer waiting — the window
    /// a launched test presses a second refresh into.
    private let delays: [String: Int]
    private let seenFile: URL
    private let portFile: URL
    private let lock = NSLock()
    private var readyPort: UInt16?
    private var broken = false

    private var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return readyPort ?? 0
    }
    private var isBroken: Bool {
        lock.lock()
        defer { lock.unlock() }
        return broken
    }

    /// Parses `{"paths": {path: {"status"?, "body"?, "etag"?, "failFirst"?,
    /// "delayMs"?}}}`: an entry naming a status always fails with it; an
    /// entry naming a body is the conditional pair; an entry naming neither
    /// is a spec mistake the launch reports loudly rather than answers with
    /// an invented 404. An entry with `failFirst > 0` is the heal shape and
    /// must name BOTH a status and a recovery body — a failing answer nobody
    /// ever recovers from is exactly the mis-spec the loud report exists for.
    /// An entry with `delayMs > 0` holds its reply that many milliseconds
    /// after recording the request — any answer shape can carry it, and a
    /// missing or nonpositive value answers at once.
    private init(specJSON: String, directory: URL) throws {
        self.seenFile = directory.appendingPathComponent(Self.seenFileName)
        self.portFile = directory.appendingPathComponent(Self.portFileName)
        guard let top = try? JSONSerialization.jsonObject(with: Data(specJSON.utf8)),
              let paths = (top as? [String: Any])?["paths"] as? [String: Any]
        else {
            throw TestFeedServerError.spec(#"the document has no "paths" object"#)
        }
        var parsed: [String: FeedReply] = [:]
        var owed: [String: Int] = [:]
        var held: [String: Int] = [:]
        for (path, raw) in paths {
            guard let entry = raw as? [String: Any] else {
                throw TestFeedServerError.spec("\"\(path)\" is not an object")
            }
            if let delay = entry["delayMs"] as? Int, delay > 0 {
                held[path] = delay
            }
            let failFirst = entry["failFirst"] as? Int ?? 0
            if failFirst > 0 {
                guard let status = entry["status"] as? Int,
                      let body = entry["body"] as? String
                else {
                    throw TestFeedServerError.spec(
                        "\"\(path)\" sets \"failFirst\" but names no status or recovery body"
                    )
                }
                parsed[path] = .recovering(
                    status: status, body: body, etag: entry["etag"] as? String
                )
                owed[path] = failFirst
            } else if let status = entry["status"] as? Int {
                parsed[path] = .failure(status: status, body: entry["body"] as? String ?? "")
            } else if let body = entry["body"] as? String {
                parsed[path] = .conditional(body: body, etag: entry["etag"] as? String)
            } else {
                throw TestFeedServerError.spec("\"\(path)\" names neither a status nor a body")
            }
        }
        self.replies = parsed
        self.failuresRemaining = owed
        self.delays = held
        self.listener = try NWListener(using: .tcp, on: .any)
    }

    /// Starts and blocks until the listener reports its ephemeral port (5 s
    /// deadline), THEN writes the port file and resets the seen file — a
    /// fetch racing an unready server would fetch the real origin, and a
    /// record read against a half-initialized pair is the silent failure this
    /// ordering forbids. Throws past the deadline: a launch whose server
    /// could not come up is a loud mistake, not a test mode to honour.
    @discardableResult
    public static func start(specJSON: String, directory: URL) throws -> TestFeedServer {
        let server = try TestFeedServer(specJSON: specJSON, directory: directory)
        server.listener.stateUpdateHandler = { [weak server] state in
            guard let server else { return }
            switch state {
            case .ready:
                if let port = server.listener.port {
                    server.lock.lock()
                    server.readyPort = port.rawValue
                    server.lock.unlock()
                }
            case .failed:
                server.lock.lock()
                server.broken = true
                server.lock.unlock()
            default:
                break
            }
        }
        server.listener.newConnectionHandler = { [weak server] connection in
            server?.serve(connection)
        }
        server.listener.start(queue: server.queue)
        let deadline = Date().addingTimeInterval(5)
        while server.port == 0 && !server.isBroken && Date() < deadline {
            usleep(20_000)
        }
        guard server.port != 0 else {
            server.listener.cancel()
            throw TestFeedServerError.notReady
        }
        try "\(server.port)".write(to: server.portFile, atomically: true, encoding: .utf8)
        try Data().write(to: server.seenFile)
        shared = server
        return server
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(into: Data(), connection: connection)
    }

    /// Accumulates until the header block is complete — TOM's requests never
    /// carry a body, so the `\r\n\r\n` is the whole message.
    private func read(into data: Data, connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
            [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = data
            if let chunk {
                accumulated.append(chunk)
            }
            let text = String(decoding: accumulated, as: UTF8.self)
            if text.contains("\r\n\r\n") {
                self.respond(to: text, connection: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(into: accumulated, connection: connection)
            }
        }
    }

    private func respond(to request: String, connection: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ")
        let rawPath = words.count > 1 ? String(words[1]) : "/"
        let path = String(rawPath.split(separator: "?").first ?? "")
        var ifNoneMatch: String?
        for header in lines.dropFirst() {
            let parts = header.split(separator: ":", maxSplits: 1,
                                     omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            if parts[0].lowercased() == "if-none-match" {
                ifNoneMatch = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        record(path: path, ifNoneMatch: ifNoneMatch)
        lock.lock()
        let reply = replies[path]
        lock.unlock()

        var head: String
        var body = Data()
        switch reply {
        case .conditional(let bodyText, let etag):
            if let etag, ifNoneMatch == etag {
                head = "HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n"
            } else {
                body = Data(bodyText.utf8)
                head = "HTTP/1.1 200 OK\r\nContent-Type: text/calendar\r\n"
                if let etag {
                    head += "ETag: \(etag)\r\n"
                }
                head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            }
        case .failure(let status, let bodyText):
            body = Data(bodyText.utf8)
            head = "HTTP/1.1 \(status) Failed\r\nContent-Length: \(body.count)\r\n"
                + "Connection: close\r\n\r\n"
        case .recovering(let status, let bodyText, let etag):
            if oweFailure(path: path) {
                // The failure beat carries no body: the fetcher refuses on
                // the status alone, and inventing a parseable ICS for a
                // response the user is never meant to ingest would be
                // scripting the client's mistake.
                head = "HTTP/1.1 \(status) Failed\r\nContent-Length: 0\r\n"
                    + "Connection: close\r\n\r\n"
            } else if let etag, ifNoneMatch == etag {
                head = "HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n"
            } else {
                body = Data(bodyText.utf8)
                head = "HTTP/1.1 200 OK\r\nContent-Type: text/calendar\r\n"
                if let etag {
                    head += "ETag: \(etag)\r\n"
                }
                head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            }
        case nil:
            head = "HTTP/1.1 404 Gone\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        var out = Data(head.utf8)
        out.append(body)
        // The seen-file record above has already happened — only the reply
        // waits. The delay rides the server's own queue: a deadline is a
        // schedule, not a second worker, so every socket write stays on one
        // thread whatever the spec asks for.
        let held = ConnectionBox(connection)
        let send: @Sendable () -> Void = { [held, out] in
            held.connection.send(content: out, completion: .contentProcessed { _ in
                held.connection.cancel()
            })
        }
        if let delay = delays[path], delay > 0 {
            queue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: send)
        } else {
            send()
        }
    }

    /// Carries a connection across the `asyncAfter` hop above, which demands
    /// a `@Sendable` closure while NWConnection is not Sendable in this SDK.
    /// The discipline is the server's own, stated at the class: the boxed
    /// connection is touched only on the server's queue — started there,
    /// read there, and answered there, delayed or not. The box holds one
    /// immutable reference, so it needs no lock; the queue is the
    /// synchronization.
    private final class ConnectionBox: @unchecked Sendable {
        let connection: NWConnection
        init(_ connection: NWConnection) { self.connection = connection }
    }

    /// Consumes one owed failure for the path, under the lock: true while
    /// the path still owes one (and the debt drops by one), false once the
    /// recovery is spent — the same "first N fail, the rest heal" rule the
    /// The old fake encoded in its `aIsBroken` flip.
    private func oweFailure(path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let owed = failuresRemaining[path], owed > 0 else { return false }
        failuresRemaining[path] = owed - 1
        return true
    }

    /// Appends the request as one JSON line, under the lock — `ifNoneMatch`
    /// is written only when present, so a reader's missing key and a client's
    /// absent header are the same answer.
    private func record(path: String, ifNoneMatch: String?) {
        lock.lock()
        defer { lock.unlock() }
        var entry: [String: Any] = ["path": path]
        if let ifNoneMatch {
            entry["ifNoneMatch"] = ifNoneMatch
        }
        guard let line = try? JSONSerialization.data(withJSONObject: entry),
              let handle = try? FileHandle(forWritingTo: seenFile)
        else { return }
        handle.seekToEndOfFile()
        handle.write(line)
        handle.write(Data("\n".utf8))
        try? handle.close()
    }
}
#endif
