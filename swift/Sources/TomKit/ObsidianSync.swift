import Foundation

/// The Obsidian export's seam: what the meeting write doors ask, so
/// `AppModel` tests hand it a fake and the real engine is only ever reached
/// behind the protocol — the `MeetingNotesPolisher` and `LaunchAtLogin`
/// pattern, one seam over.
public protocol ObsidianSyncing {
    /// Writes or refreshes the one meeting's note file in the chosen folder.
    /// `previous`, when given, is the row as it stood before the edit: if the
    /// edit moved the meeting to a different file, the destination is written
    /// first and the old file is deleted only after that write succeeds, and
    /// only while its bytes still equal TOM's rendering of that previous
    /// state — a file the user has touched since stays, and a refused
    /// destination leaves the old file intact. No folder chosen is not an
    /// error: the export is off, and silence is the right answer.
    func syncMeeting(id: Int64, previous: Meeting?) throws

    /// Every saved 1:1, person by person, oldest first — the bulk import
    /// behind the folder's first choice and the Settings **Sync now** button.
    /// Answers the number of files written. Idempotent: re-running rewrites
    /// the marked blocks and touches nothing else.
    @discardableResult
    func syncAll() throws -> Int
}

/// The engine behind the protocol: one markdown note file per 1:1, under
/// `One on Ones/<Person>/<YYYY-MM-DD>.md` in the folder the user chose. The folder
/// *choice* lives in the settings table (the path string — a machine choice
/// like the recap's CC); the security-scoped *bookmark* lives in
/// `UserDefaults` under `bookmarkDefaultsKey`, because it is an OS capability
/// grant, not user data: the release build is sandboxed, and without the
/// bookmark a chosen folder is reachable only until the window closes. Debug
/// builds run unsandboxed, where the plain path stands on its own and the
/// bookmark is simply absent.
///
/// The file contract: TOM-created files start with YAML frontmatter (written
/// once — Obsidian only reads it at position 0), then a marker block between
/// `<!-- tom:start -->` and `<!-- tom:end -->`. A rewrite replaces only what
/// is between the markers, so anything written in Obsidian outside them
/// survives every Tom edit. A file TOM did not create — one the user already
/// had at the meeting's natural path — is *adopted*: the block is appended
/// (or, once the markers exist, rewritten between them), no frontmatter is
/// forced onto it, and its meeting id rides inside the block as a
/// `<!-- tom:meeting N -->` comment, since the frontmatter cannot. A file
/// with no markers at all is appended to and nothing else touched. TOM never
/// deletes a vault file, with the one exception of a meeting's own old file
/// after a date move, and only while that file is still pure TOM output.
public struct ObsidianSync: ObsidianSyncing {
    /// The `UserDefaults` key the folder's security-scoped bookmark rides.
    public static let bookmarkDefaultsKey = "obsidianFolderBookmark"

    /// The subfolder every note lands in, under the chosen folder — spelled
    /// out, because the colon in "1:1" is not a safe directory name across
    /// file systems and sync tools.
    static let noteSubfolder = "One on Ones"

    /// The markers wrapping TOM's generated block — the contract that keeps
    /// vault-side writing alive across Tom edits.
    static let markerStart = "<!-- tom:start -->"
    static let markerEnd = "<!-- tom:end -->"

    private let service: TomService
    private let defaults: UserDefaults
    private let calendar: Calendar
    /// The file-read seam: every read inside a write goes through here, so
    /// the suite can stage an intervening edit deterministically — the
    /// conflict guard's second read answers what the file stands as *now*,
    /// and a seam answer of different bytes is exactly the race the guard
    /// exists for. Production reads the file, and the default keeps that
    /// shape.
    private let diskRead: (URL) throws -> String

    public init(
        service: TomService,
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current,
        diskRead: ((URL) throws -> String)? = nil
    ) {
        self.service = service
        self.defaults = defaults
        self.calendar = calendar
        self.diskRead = diskRead ?? { url throws -> String in
            try String(contentsOf: url, encoding: .utf8)
        }
    }

    // MARK: - The protocol's doors

    public func syncMeeting(id: Int64, previous: Meeting?) throws {
        let meeting = try service.getMeeting(id: id)
        let person = try service.getPerson(id: meeting.personId)
        guard let folder = try resolveFolder() else { return }
        try ensureFolderExists(folder)
        try withAccess(folder) {
            // The destination writes FIRST: a refused destination — a
            // conflict, or a note the ownership rule leaves alone — must
            // leave the old file intact, so the old note goes only once the
            // new one is safely in place. Deleting first would lose the
            // meeting's only file whenever the destination refused.
            let writtenURL = try write(meeting: meeting, person: person, in: folder)
            if let writtenURL, let previous,
               previous.occurredAt != meeting.occurredAt
                   || previous.personId != meeting.personId {
                try removePreviousIfPure(previous, movedTo: writtenURL, in: folder)
            }
        }
    }

    @discardableResult
    public func syncAll() throws -> Int {
        guard let folder = try resolveFolder() else { return 0 }
        try ensureFolderExists(folder)
        let people = try service.listPeople(includeArchived: true)
        // One bulk read instead of one `listMeetings` call per person. The
        // bulk method answers newest first, so each person's group is sorted
        // back to the ascending date order the collision walk expects — the
        // same order the per-person read produced.
        let meetingsByPerson = Dictionary(
            grouping: try service.listRecentMeetings(limit: 1_000_000),
            by: \.personId
        )
        var written = 0
        // The security-scoped access is hoisted around the whole walk: one
        // grant for the batch, not one per file.
        try withAccess(folder) {
            for person in people {
                for meeting in (meetingsByPerson[person.id] ?? [])
                    .sorted(by: { $0.occurredAt < $1.occurredAt }) {
                    let didWrite = try write(meeting: meeting, person: person, in: folder) != nil
                    // A left-alone or conflicted note wrote no file, so it is
                    // not counted — the count is files written, nothing else.
                    if didWrite { written += 1 }
                }
            }
        }
        return written
    }

    // MARK: - The folder

    /// The chosen folder, bookmark-resolved when a bookmark stands for it and
    /// the plain path when it does not — the debug build's shape, and the
    /// fallback when a bookmark has gone stale. `nil` is "no folder chosen":
    /// the export is off, and every door answers silence rather than a problem
    /// banner for a feature nobody turned on.
    private func resolveFolder() throws -> URL? {
        guard let path = try service.obsidianFolder(), !path.isEmpty else { return nil }
        if let data = defaults.data(forKey: Self.bookmarkDefaultsKey) {
            // This SDK's resolver reports staleness through an `inout Bool`
            // (the older shape was an optional pointer); a stale bookmark
            // falls through to the plain path, exactly as a debug build
            // that never made one does.
            var stale = false
            if let bookmarked = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), !stale {
                return bookmarked
            }
        }
        return URL(fileURLWithPath: path)
    }

    /// The chosen folder must still be a folder: a vault moved or deleted out
    /// from under the choice is a published problem, not a directory TOM
    /// quietly recreates somewhere.
    private func ensureFolderExists(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw TomError(
                message: "The Obsidian folder is no longer there — pick it again in Settings"
            )
        }
    }

    /// Runs `body` inside the folder's security-scoped access — the release
    /// build's sandbox keeps the grant alive through the bookmark, and the
    /// calls are harmless no-ops unsandboxed.
    private func withAccess<T>(_ folder: URL, _ body: () throws -> T) throws -> T {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    // MARK: - The file's place and shape

    /// Whether `url` stands under `root` after symlink resolution and
    /// standardization — the vault-root guard. The resolved path is what
    /// a read or write would actually touch: a symlink the user planted
    /// where a folder would go resolves out of the vault, and TOM refuses
    /// rather than writes outside the folder the user chose. Checked
    /// before any read, write, or delete of a derived path.
    static func staysUnder(_ url: URL, root: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardized.path
        let rootPath = root.resolvingSymlinksInPath().standardized.path
        return resolved == rootPath || resolved.hasPrefix(rootPath + "/")
    }

    /// Whether `url` is a symlink — the path itself, never its target: a
    /// failed check answers "not a symlink", and the resolved-path guard
    /// still stands behind every operation.
    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
    }

    /// Whether TOM may touch `url` at all: its resolved path stays under the
    /// chosen folder AND the path itself is not a symlink. The no-follow
    /// discipline every read, write, and delete of a derived path runs
    /// behind — a planted symlink stands between TOM and whatever it points
    /// at, and following it would read or write outside the vault the user
    /// chose.
    static func isVaultLocal(_ url: URL, root: URL) -> Bool {
        staysUnder(url, root: root) && !isSymbolicLink(url)
    }

    /// Where the meeting's file stands: `One on Ones/<Person>/<day>.md`, with the
    /// day's file already claimed by another meeting pushing this one to
    /// `…-2.md`, `…-3.md` — a file already tagged to this meeting is this
    /// meeting's file, wherever the walk lands.
    private func noteURL(for meeting: Meeting, person: Person, in folder: URL) throws -> URL {
        let personDir = folder
            .appendingPathComponent(Self.noteSubfolder, isDirectory: true)
            .appendingPathComponent(Self.sanitize(person.name), isDirectory: true)
        // The resolved person directory must stand under the chosen
        // folder before the walk reads anything inside it: a symlink
        // planted there points the walk — and every write it lands — out
        // of the vault.
        guard Self.staysUnder(personDir, root: folder) else {
            throw TomError(
                message: "The Obsidian path for \(person.name) points outside the chosen folder — TOM refuses to write there"
            )
        }
        let day = Self.dayString(for: meeting.occurredAt, calendar: calendar)
        var candidate = personDir.appendingPathComponent("\(day).md", isDirectory: false)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            // A candidate that is a symlink — or resolves out of the
            // vault — is never read: the walk moves on, leaving it exactly
            // where it is, and the meeting lands on the next free file.
            // Following it would reach outside the chosen folder.
            guard Self.isVaultLocal(candidate, root: folder) else {
                candidate = personDir.appendingPathComponent("\(day)-\(index).md", isDirectory: false)
                index += 1
                continue
            }
            // A file claimed by this meeting is its file; a file with no
            // claim at all — one the user wrote — is one TOM adopts; a file
            // claimed by another meeting, or one that cannot be read at all,
            // is left exactly where it is and the walk moves on.
            guard let text = try? String(contentsOf: candidate, encoding: .utf8) else {
                candidate = personDir.appendingPathComponent("\(day)-\(index).md", isDirectory: false)
                index += 1
                continue
            }
            let claimed = Self.claimedMeetingID(text)
            if claimed == nil || claimed == meeting.id { return candidate }
            candidate = personDir.appendingPathComponent("\(day)-\(index).md", isDirectory: false)
            index += 1
        }
        return candidate
    }

    /// The meeting id a file claims, in either of the two stamp forms — the
    /// frontmatter line TOM-created files carry, or the marker comment an
    /// adopted file's id rides in. `nil` is "no claim": the collision walk
    /// adopts such a file, and the purity check never deletes one.
    static func claimedMeetingID(_ text: String) -> Int64? {
        let idKey = "tom_meeting_id: "
        let stampOpen = "<!-- tom:meeting "
        let stampClose = " -->"
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(idKey), let id = Int64(trimmed.dropFirst(idKey.count)) {
                return id
            }
            if trimmed.hasPrefix(stampOpen), trimmed.hasSuffix(stampClose),
               let id = Int64(
                   trimmed.dropFirst(stampOpen.count).dropLast(stampClose.count)
               ) {
                return id
            }
        }
        return nil
    }

    /// The comment line an adopted file's claim rides in — the id form that
    /// survives a file whose frontmatter TOM did not write.
    static func stamp(_ id: Int64) -> String {
        "<!-- tom:meeting \(id) -->"
    }

    /// The person's name as a path component: trimmed, the two characters
    /// macOS paths cannot carry cleanly (`/` and `:`) replaced with dashes,
    /// and a blank falling back to a word that names the situation. The two
    /// segments that walk out of any directory — `.` and `..` — fall back
    /// the same way a blank does: a user-derived name never rides into a
    /// path as a traversal.
    static func sanitize(_ name: String) -> String {
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard cleaned != ".", cleaned != ".." else { return "Unknown" }
        return cleaned.isEmpty ? "Unknown" : cleaned
    }

    /// The person's name as an Obsidian tag path: lowercase; letters,
    /// numbers, `-`, and `_` are kept; every run of anything else collapses
    /// to a single `-` (so `Paul O'Brien` → `paul-o-brien`, `A/B:C` →
    /// `a-b-c`); a kept `-` meeting a collapsed run folds into it too
    /// (`Ada - Lovelace` → `ada-lovelace`); leading and trailing `-` are
    /// trimmed; an empty result falls back to a word that names the
    /// situation. The shape `sanitize` gives the folder, narrowed to what
    /// tags allow.
    static func tagSlug(_ name: String) -> String {
        var slug = ""
        var dashPending = false
        for character in name.lowercased() {
            if character.isLetter || character.isNumber || character == "-" || character == "_" {
                if dashPending {
                    slug.append("-")
                    dashPending = false
                }
                slug.append(character)
            } else if !slug.isEmpty {
                dashPending = true
            }
        }
        // A kept `-` beside a collapsed run would double up (`Ada - Lovelace`
        // → `ada---lovelace`); every run folds to one.
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }
        while slug.hasPrefix("-") { slug.removeFirst() }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "unknown" : slug
    }

    /// The meeting's local calendar day, `YYYY-MM-DD` — built from calendar
    /// components, the `calendarDay` identifier's pattern, so the name names
    /// the same local day the app draws for the meeting.
    static func dayString(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// Quotes inside a double-quoted YAML scalar escaped the way the scalar
    /// demands — backslash first, then the quote.
    static func yamlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// The whole file TOM writes for a meeting it creates — frontmatter over
    /// the marker block. The purity check's reference, and what a fresh file
    /// is created from.
    func render(meeting: Meeting, person: Person) -> String {
        let day = Self.dayString(for: meeting.occurredAt, calendar: calendar)
        return Self.fileBody(
            frontmatter: Self.frontmatter(meeting: meeting, person: person, day: day),
            block: Self.blockBody(meeting: meeting, person: person, day: day)
        )
    }

    /// The file's frontmatter — written once, at creation: Obsidian only
    /// reads YAML at position 0, and a later rewrite must not clobber tags
    /// or keys the user has added up there.
    static func frontmatter(meeting: Meeting, person: Person, day: String) -> String {
        var text = "---\n"
        text += "title: \"\(yamlEscape("\(person.name) — \(day)"))\"\n"
        text += "person: \"\(yamlEscape(person.name))\"\n"
        text += "date: \(day)\n"
        text += "tags: [\"1:1\", \"person/\(tagSlug(person.name))\"]\n"
        text += "tom_meeting_id: \(meeting.id)\n"
        text += "---\n\n"
        return text
    }

    /// The marker block's body: the heading, the summary line, the
    /// duration/channel line when either stands, then the meeting's note
    /// fields — only the ones with something written, in schema order (the
    /// recap's omit-blanks rule). Every user-derived string rides through
    /// `escapeDelimiters`, so a note field carrying a reserved delimiter
    /// verbatim cannot forge a block boundary the next sync reads.
    static func blockBody(meeting: Meeting, person: Person, day: String) -> String {
        // The heading's date is a wikilink — it resolves to the vault's
        // daily note when the vault uses the default `YYYY-MM-DD` format,
        // and forms the graph's date hub either way — and the tag line
        // below it is the person's hub for the graph and tag search. Both
        // ride the marker block, so every rewrite re-shapes them.
        var text = "# \(escapeDelimiters(person.name)) — [[\(day)]]\n\n"
        text += "#person/\(tagSlug(person.name))\n\n"
        let summary = meeting.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            text += "*\(escapeDelimiters(summary))*\n\n"
        }
        var meta: [String] = []
        if let minutes = meeting.durationMin {
            meta.append("**Duration:** \(minutes) min")
        }
        if let channel = meeting.channel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !channel.isEmpty {
            meta.append("**Channel:** \(escapeDelimiters(channel))")
        }
        if !meta.isEmpty {
            text += meta.joined(separator: " · ") + "\n\n"
        }
        // The note sections render from the meeting's own frozen field
        // snapshot, in schema order, under each field's label — a meeting
        // recorded under a custom schema exports its own fields, not a fixed
        // four. Blank fields are omitted (the recap's omit-blanks rule).
        for field in meeting.fields {
            let trimmed = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                text += "## \(escapeDelimiters(field.label))\n\n\(escapeDelimiters(trimmed))\n\n"
            }
        }
        return text
    }

    /// Frontmatter over the marker block — the whole file's shape.
    static func fileBody(frontmatter: String, block: String) -> String {
        frontmatter + markerStart + "\n" + block + markerEnd + "\n"
    }

    // MARK: - The writes

    /// The marker block a file Tom owns: exactly one `markerStart` and one
    /// `markerEnd` standing as exact delimiter LINES — a trailing carriage
    /// return tolerated, nothing else — with the end after the start. The
    /// answer is the start line's first index and the end line's last index
    /// *including* its newline, so the rewrite splices the block in without
    /// growing or eating a line break at either seam. A forged substring, a
    /// duplicated line, or an end before its start is no block at all: the
    /// caller leaves the note alone rather than reshape the wrong region of
    /// the user's file.
    static func tomOwnedBlock(in text: String) -> (start: String.Index, end: String.Index)? {
        var start: String.Index?
        var end: String.Index?
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            // The line's end: the first LF, or the CR+LF cluster Swift
            // counts as one Character — `firstIndex(of: "\n")` would never
            // see a CRLF file's breaks, because there the LF never stands
            // alone. The slice stops before the break either way, so a CRLF
            // line reads exactly as its LF twin.
            let lineEnd = text[lineStart...]
                .firstIndex { $0 == "\n" || $0 == "\r\n" } ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            if line == Self.markerStart {
                if start != nil { return nil }
                start = lineStart
            } else if line == Self.markerEnd {
                if end != nil { return nil }
                // The end's boundary swallows the line's break: the seam
                // after the block keeps exactly what followed it, never one
                // break more or less.
                end = lineEnd == text.endIndex ? lineEnd : text.index(after: lineEnd)
            }
            if lineEnd == text.endIndex { break }
            lineStart = text.index(after: lineEnd)
        }
        guard let start, let end, start < end else { return nil }
        return (start, end)
    }

    /// A zero-width space, the invisible escape: user text carrying a
    /// reserved delimiter verbatim would forge a block boundary the next
    /// sync reads as exact, so the delimiter keeps its shape on screen and
    /// stops being the exact line a marker match reads.
    static func escapeDelimiters(_ text: String) -> String {
        text
            .replacingOccurrences(of: markerStart, with: "<!--\u{200B}tom:start -->")
            .replacingOccurrences(of: markerEnd, with: "<!--\u{200B}tom:end -->")
    }

    /// Writes or refreshes one meeting's file: create it when absent (the
    /// whole TOM shape), rewrite only the marked block when the file already
    /// carries exactly one marker block, append the block when the file
    /// carries no marker material at all — everything the file holds is
    /// kept, and no frontmatter is forced onto a file that does not start
    /// with one. A file whose markers are ambiguous, forged, or carrying no
    /// claim of this meeting is left alone, and a file that changed on disk
    /// since the read that produced this merge is skipped rather than
    /// clobbered.
    /// - Returns: the file that was written, or `nil` (a left-alone or
    /// conflicted note writes nothing).
    private func write(meeting: Meeting, person: Person, in folder: URL) throws -> URL? {
        let url = try noteURL(for: meeting, person: person, in: folder)
        // The destination is vault-local before anything reads or writes
        // it: the walk left it a regular file or nothing, but a symlink
        // planted in between — or a dangling one, which the walk's
        // existence check never sees — must be refused, not followed.
        guard Self.isVaultLocal(url, root: folder) else {
            throw TomError(
                message: "The Obsidian path for \(person.name) points outside the chosen folder — TOM refuses to write there"
            )
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // The read that feeds the merge. A read that throws is either
        // absence — the create path — or a file that stands but cannot be
        // read: the latter is a refusal, never an empty file to overwrite.
        let existing: String
        if let text = try? diskRead(url) {
            existing = text
        } else if FileManager.default.fileExists(atPath: url.path) {
            throw TomError(
                message: "The Obsidian note for \(person.name) could not be read — the note was left alone"
            )
        } else {
            existing = ""
        }
        let day = Self.dayString(for: meeting.occurredAt, calendar: calendar)
        // Where the id rides is decided by what the file is: a file TOM
        // created carries it in frontmatter at position 0, and everything
        // else TOM writes to is one it adopted — frontmatter cannot be forced
        // onto those, so the adopted file's id rides inside the marker block.
        // The ownership rule below reads the same claim: a file that no
        // longer carries this meeting's claim is not Tom's to reshape — the
        // old healing re-stamp died with it, because a claim-less marker pair
        // is exactly what a forgery looks like.
        let tomCreated = existing.hasPrefix("---\n") && Self.claimedMeetingID(existing) != nil
        let stamp = existing.isEmpty || tomCreated ? "" : Self.stamp(meeting.id) + "\n"
        let block = stamp + Self.blockBody(meeting: meeting, person: person, day: day)
        let text: String
        if existing.isEmpty {
            text = Self.fileBody(
                frontmatter: Self.frontmatter(meeting: meeting, person: person, day: day),
                block: block
            )
        } else if let (blockStart, blockEnd) = Self.tomOwnedBlock(in: existing),
                  Self.claimedMeetingID(existing) == meeting.id {
            // Tom-owned: exactly one exact-line block, and the file claims
            // this meeting — the block between the markers is reshaped, and
            // everything outside it stands.
            text = String(existing[..<blockStart])
                + Self.markerStart + "\n" + block + Self.markerEnd + "\n"
                + String(existing[blockEnd...])
        } else if existing.contains(Self.markerStart) || existing.contains(Self.markerEnd) {
            // Marker material the ownership rule will not claim: forged,
            // ambiguous, or carrying no claim of this meeting. The note is
            // not Tom's to shape, and appending over it would only pile a
            // second block onto the ambiguity. Left alone.
            return nil
        } else {
            text = existing + "\n" + Self.markerStart + "\n" + block + Self.markerEnd + "\n"
        }
        // The read that produced this merge must still be the file: an
        // editor — in Obsidian or elsewhere — touched it since, and the
        // replacement would clobber whatever landed in between. The note is
        // left alone and the conflict reported; a skipped write is never a
        // silent one. The comparison is raw bytes, not String equality:
        // canonically equivalent spellings (NFC vs NFD) read equal as
        // Characters but are not the same file, and a guard that called
        // them equal would clobber the edit that landed in between. A file
        // that has gone missing matches an empty first read; one that stands
        // but cannot be read is a conflict, never a match.
        let reRead: Data?
        if let text = try? diskRead(url) {
            reRead = Data(text.utf8)
        } else if !FileManager.default.fileExists(atPath: url.path) {
            reRead = Data()
        } else {
            reRead = nil
        }
        guard reRead == Data(existing.utf8) else {
            throw TomError(
                message: "The Obsidian note for \(person.name) changed on disk since TOM read it — the note was left alone; sync again to retry"
            )
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The moved-file rule's half: the meeting's old file, while its bytes
    /// still equal TOM's rendering of the row as it stood before the edit,
    /// goes. A file the user has touched — or one that never was pure TOM
    /// output — stays exactly where it is; TOM never deletes vault writing.
    /// The purity comparison reads the file's disk bytes against the
    /// rendered bytes directly: canonically equivalent spellings (NFC vs
    /// NFD) read equal as Characters but are not the same file, and a
    /// purity check that called them equal would delete a file the user
    /// had touched. A file that cannot be read is never pure: nothing is
    /// deleted.
    private func removePreviousIfPure(
        _ previous: Meeting, movedTo destination: URL, in folder: URL
    ) throws {
        // A same-day time edit lands on the same file: the "old" note is
        // the note just written, and its bytes are now TOM's own rendering
        // — a purity check would read them, call the file pure, and delete
        // the meeting's only file. An identical destination path means no
        // move happened: nothing to delete.
        let person = try service.getPerson(id: previous.personId)
        let url = try noteURL(for: previous, person: person, in: folder)
        guard url.path != destination.path else { return }
        // The no-follow discipline stands before the read, as much as the
        // walk and the writes: a planted symlink is never read through nor
        // deleted, and the delete only lands where the resolution stayed
        // inside the chosen vault.
        guard Self.isVaultLocal(url, root: folder),
              let disk = try? Data(contentsOf: url),
              disk == Data(render(meeting: previous, person: person).utf8) else {
            return
        }
        try FileManager.default.removeItem(at: url)
    }
}
