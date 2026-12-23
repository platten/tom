import Foundation

// The C ABI: four functions loaded at run time by `dlopen` — no link-time
// coupling, so nothing in this package had to be built against the Rust
// headers. The signatures are the ones `rust/bridge/src/ffi/mod.rs` exports;
// keeping them as named typealiases means the `dlsym` casts read as the C
// types they mirror.

typealias TomOpenFn = @convention(c) (
    UnsafePointer<CChar>?,
    UnsafeMutablePointer<UInt64>?,
    UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32
typealias TomCallFn = @convention(c) (
    UInt64,
    UnsafePointer<CChar>,
    UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32
typealias TomFreeStringFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
typealias TomCloseFn = @convention(c) (UInt64) -> Void

private let TOM_OK: Int32 = 0

/// The bridge refusing something, carrying the Rust `TomError` message
/// verbatim. Every error that reaches the UI comes from here or from a fetch, and
/// its text is written to be shown, not parsed — so this is what `"\(error)"`
/// must print. `CustomStringConvertible` makes that true even when the value is
/// held as `any Error` (a bare `LocalizedError` would print its type name in
/// string interpolation).
public struct TomError: Error, CustomStringConvertible, LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Opens the C ABI exactly once per process-facing object. It holds the loaded
/// library and its four symbols; `Bridge` is `Sendable` because all four are
/// plain C function pointers and the library handle is a raw pointer — moving it
/// between threads is safe, the *handle it opens* is where the single-thread rule
/// begins (see `TomService`).
public final class Bridge: Sendable {
    /// The `dlopen` handle, kept as the token that the image is mapped for the
    /// process's lifetime — it is never passed to `dlclose` (see `load`).
    /// `nonisolated(unsafe)` because `UnsafeMutableRawPointer` is not `Sendable`
    /// while the pointer is inert after load: nothing dereferences it from here
    /// on, and the symbols captured at load time keep working with it unmapped
    /// by nobody.
    nonisolated(unsafe) let library: UnsafeMutableRawPointer
    let openFn: TomOpenFn
    let callFn: TomCallFn
    let freeStringFn: TomFreeStringFn
    let closeFn: TomCloseFn

    private init(
        library: UnsafeMutableRawPointer,
        openFn: TomOpenFn,
        callFn: TomCallFn,
        freeStringFn: TomFreeStringFn,
        closeFn: TomCloseFn
    ) {
        self.library = library
        self.openFn = openFn
        self.callFn = callFn
        self.freeStringFn = freeStringFn
        self.closeFn = closeFn
    }

    /// Where to look for `libtom_bridge.dylib`, in order: inside a built app
    /// bundle, an explicit override, then the cargo workspace target dir for a
    /// checkout. The embed phase builds `--manifest-path rust/bridge/Cargo.toml`,
    /// so cargo writes to the workspace root's `target/`, not `rust/target/`;
    /// under `swift test` the working directory is the package root, so the
    /// parent's `target/debug` is the checkout answer.
    static func candidatePaths() -> [String] {
        var paths: [String] = []
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Frameworks/libtom_bridge.dylib")
            .path
        paths.append(bundled)
        if let override = ProcessInfo.processInfo.environment["TOM_BRIDGE_DYLIB"] {
            paths.append(override)
        }
        let cwd = FileManager.default.currentDirectoryPath
        paths.append((cwd + "/target/debug/libtom_bridge.dylib" as NSString).standardizingPath)
        paths.append((cwd + "/../target/debug/libtom_bridge.dylib" as NSString).standardizingPath)

        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// Finds and loads the library, resolving the four symbols. On a genuinely
    /// broken build (a dylib missing one symbol) the loaded image is left
    /// mapped — the same rule as everywhere else here: never `dlclose`, because
    /// the loaded library may already hold Rust state no caller can hand back,
    /// and this is a startup-failure leak on the way to a hard error.
    public static func load() throws -> Bridge {
        var looked: [String] = []
        for candidate in candidatePaths() {
            looked.append(candidate)
            guard FileManager.default.fileExists(atPath: candidate) else { continue }
            guard let lib = dlopen(candidate, RTLD_NOW | RTLD_LOCAL) else {
                let reason = dlerror().map { String(cString: $0) } ?? "dlopen failed"
                throw TomError(message: "found \(candidate) but could not load it: \(reason)")
            }
            func symbol<T>(_ name: String, as type: T.Type) throws -> T {
                guard let pointer = dlsym(lib, name) else {
                    throw TomError(message: "libtom_bridge.dylib is missing the symbol \(name)")
                }
                return unsafeBitCast(pointer, to: type)
            }
            let open: TomOpenFn = try symbol("tom_open", as: TomOpenFn.self)
            let call: TomCallFn = try symbol("tom_call", as: TomCallFn.self)
            let free: TomFreeStringFn = try symbol("tom_free_string", as: TomFreeStringFn.self)
            let close: TomCloseFn = try symbol("tom_close", as: TomCloseFn.self)
            return Bridge(library: lib, openFn: open, callFn: call, freeStringFn: free, closeFn: close)
        }
        throw TomError(
            message: "libtom_bridge.dylib was not found — looked in \(looked.joined(separator: ", ")); "
                + "build it with `cargo build -p tom-bridge`"
        )
    }

    /// Opens a database and hands back its handle. A nil path is the in-memory
    /// database; on refusal the Rust message is thrown verbatim (and freed).
    func open(path: String?) throws -> UInt64 {
        var handle: UInt64 = 0
        var message: UnsafeMutablePointer<CChar>?
        let rc: Int32 = if let path {
            path.withCString { openFn($0, &handle, &message) }
        } else {
            openFn(nil, &handle, &message)
        }
        defer { freeStringFn(message) }
        guard rc == TOM_OK else {
            let text = message.map { String(cString: $0) } ?? "tom_open failed (code \(rc))"
            throw TomError(message: text)
        }
        return handle
    }

    /// Closes a handle. `0` is the "already closed" marker and a no-op, matching
    /// `tom_close`'s contract, so a second call cannot double-free.
    func close(handle: UInt64) {
        guard handle != 0 else { return }
        closeFn(handle)
    }

    /// One round trip: write the request, read the reply. The reply is always a
    /// JSON envelope even when the handle is closed or the request was garbage
    /// (`dispatch.rs` guarantees this), so the envelope — not the `tom_call`
    /// return code — is what decides ok vs err. The reply string is freed here;
    /// the caller never sees the raw pointer.
    func callRaw(handle: UInt64, request: String) throws -> String {
        var out: UnsafeMutablePointer<CChar>?
        let rc = request.withCString { callFn(handle, $0, &out) }
        defer { freeStringFn(out) }
        guard let out else {
            throw TomError(message: "tom_call wrote no response (code \(rc))")
        }
        return String(cString: out)
    }
}

// MARK: - Wire message shapes
//
// A request is `{"method": "<snake_case>", "params": {...}}`; the `params` object
// is always present, empty for the six methods that take nothing. Params are
// built as a dictionary with literal snake_case keys, because JSONEncoder's
// `.convertToSnakeCase` strategy transforms a synthesized struct's *property*
// names but not the keys you hand it in a dictionary — so the keys here are
// already in wire form and pass through untouched. Struct values placed inside
// (drafts, a whole `Meeting`) still get their camelCase properties converted.

/// Type-erases an encodable value so a single `[String: AnyEncodable]` can hold
/// a `Bool`, an `Int64?`, a `CalendarDay`, or a whole draft.
struct AnyEncodable: Encodable {
    let base: any Encodable
    init(_ base: any Encodable) { self.base = base }

    func encode(to encoder: Encoder) throws {
        // A `Date` wrapped directly as a parameter value never meets the
        // encoder's `.custom` date strategy: that strategy only fires where
        // JSONEncoder's own box dispatch sees the `Date` — a top-level encode,
        // or a `Date` field of a struct encoding through its container (which
        // is why drafts carrying `occurredAt` arrive as RFC 3339 just fine).
        // Delegating instead calls `Date`'s own conformance, which writes
        // epoch seconds as a Double, and chrono refuses a number where it
        // reads a timestamp. So format it here, through the same
        // `TomTimestamp.format` the strategy closure uses. The `as?` also
        // unwraps an `.some` inside a wrapped optional; a wrapped `nil` falls
        // through and encodes null, which is correct.
        if let date = base as? Date {
            var container = encoder.singleValueContainer()
            try container.encode(TomTimestamp.format(date))
            return
        }
        try base.encode(to: encoder)
    }
}

struct WireRequest: Encodable {
    let method: String
    let params: [String: AnyEncodable]
}

/// Reads `{"ok": …}` or `{"err": "message"}`. An error is raised right here, in
/// decoding, so every typed call path surfaces a Rust refusal as `TomError`
/// before it ever looks for a payload; a body with neither key is a broken reply,
/// not a value.
struct WireEnvelope<Result: Decodable>: Decodable {
    enum Key: String, CodingKey { case ok, err }
    let ok: Result?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if let message = try container.decodeIfPresent(String.self, forKey: .err) {
            throw TomError(message: message)
        }
        guard container.contains(.ok) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "reply had neither ok nor err")
            )
        }
        ok = try container.decodeIfPresent(Result.self, forKey: .ok)
    }
}

/// Stands in for the payload of a method that returns `()` — the envelope says
/// `{"ok": null}`. It decodes from anything without reading it, so a void call
/// cannot fail on the shape of a payload it does not use.
struct NoPayload: Decodable {
    init(from decoder: Decoder) throws {}
}

// MARK: - The shared codecs
//
// One encoder and one decoder, configured identically, are what every typed call
// uses, so requests and replies stay mirror images. Dates never use Foundation's
// stock `.iso8601` strategy because that formatter refuses chrono's
// variable-precision fractional seconds; the custom strategies below route
// through `TomTimestamp`, which handles both forms.

func makeTomEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.dateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(TomTimestamp.format(date))
    }
    return encoder
}

func makeTomDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let date = TomTimestamp.parse(text) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "not an RFC 3339 timestamp: \(text)")
            )
        }
        return date
    }
    return decoder
}

/// RFC 3339 `DateTime<Utc>` ↔ `Date`, written by hand.
///
/// Encoding is whole-second UTC with a trailing `Z`. Decoding accepts exactly
/// what chrono writes: a whole second, optionally followed by one to nine
/// fractional digits, then `Z`. Foundation's `ISO8601DateFormatter` could not be
/// used for reading because it only accepts a fixed set of fractional lengths,
/// while chrono emits a fraction only when the instant is not a whole second.
public enum TomTimestamp {
    /// Whole-second UTC, e.g. `2026-11-02T10:00:00Z`. Hand-rolled (days-from-civil
    /// arithmetic over the epoch) so no formatter, calendar, or timezone is
    /// allocated per call and no shared non-`Sendable` state exists. Fractional
    /// seconds are truncated, which is what we want when echoing a whole-second
    /// stamp back out.
    public static func format(_ date: Date) -> String {
        let total = floor(date.timeIntervalSince1970)
        let days = Int(floor(total / 86_400))
        let tod = total - Double(days) * 86_400
        // civil_from_days (proleptic Gregorian, epoch 1970-01-01)
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        let hour = Int(tod / 3600)
        let minute = Int(tod / 60) % 60
        let second = Int(tod) % 60
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
            + "T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2))Z"
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        var text = String(value)
        while text.count < width { text = "0" + text }
        return text
    }

    /// Parses the wire form strictly; anything else is `nil`, not a guess. The
    /// caller decides what an unparseable stamp means (a decode throws;
    /// `backupStamp` shows the text verbatim instead). A single pass over the
    /// UTF-8 bytes — no array, calendar, or timezone allocation — and
    /// deliberately strict: only ASCII digits and the exact chrono shape pass.
    public static func parse(_ text: String) -> Date? {
        var iter = text.utf8.makeIterator()
        func digit() -> Int? {
            guard let b = iter.next(), b >= 0x30, b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }
        func expect(_ byte: UInt8) -> Bool { iter.next() == byte }
        func pair() -> Int? {
            guard let a = digit(), let b = digit() else { return nil }
            return a * 10 + b
        }
        guard let y1 = digit(), let y2 = digit(), let y3 = digit(), let y4 = digit(),
              expect(0x2D /* - */), let month = pair(), expect(0x2D), let day = pair(),
              expect(0x54 /* T */), let hour = pair(), expect(0x3A /* : */),
              let minute = pair(), expect(0x3A), let second = pair()
        else { return nil }
        let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
        guard hour < 24, minute < 60, second < 60 else { return nil }

        var fraction = 0.0
        guard let separator = iter.next() else { return nil }
        if separator == 0x2E /* . */ {
            var value = 0
            var count = 0
            var byte: UInt8? = iter.next()
            while let b = byte, b != 0x5A /* Z */ {
                guard b >= 0x30, b <= 0x39 else { return nil }
                value = value * 10 + Int(b - 0x30)
                count += 1
                byte = iter.next()
            }
            guard count > 0, count <= 9, byte == 0x5A, iter.next() == nil else { return nil }
            fraction = Double(value) / pow(10.0, Double(count))
        } else {
            guard separator == 0x5A /* Z */, iter.next() == nil else { return nil }
        }

        // Reject an impossible day (Feb 30) instead of rolling it over.
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let daysInMonth = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= daysInMonth[month - 1] else { return nil }

        // days_from_civil (proleptic Gregorian) → epoch seconds, matching the
        // calendar-based composition this replaced.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        return Date(
            timeIntervalSince1970:
                Double(days) * 86_400 + Double(hour * 3600 + minute * 60 + second) + fraction
        )
    }
}
