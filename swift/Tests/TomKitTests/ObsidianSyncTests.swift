import XCTest

@testable import TomKit

// The Obsidian export engine, end to end against a real service on a scratch
// folder: the path rule, the file contract (frontmatter over the marker
// block), the adoption contract for files the user already had, the marker
// rewrite's promise, the moved-file rule, and the bulk import's count. The
// folder is a plain path — a unit test never holds the sandbox's bookmark,
// and the engine falls back to the path exactly as a debug build runs on.

final class ObsidianSyncTests: XCTestCase {
    private var service: TomService?
    private var folder: URL?

    override func setUpWithError() throws {
        try skipUnlessBridgeBuilt()
        service = try TestSupport.makeInMemoryService()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tom-obsidian-sync-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        try service?.setObsidianFolder(folder.path)
        // The bookmark is an OS grant the app's folder door writes; a unit
        // test never has one, and a stale key from an older run must not
        // shadow the path.
        UserDefaults.standard.removeObject(forKey: ObsidianSync.bookmarkDefaultsKey)
    }

    override func tearDownWithError() throws {
        service?.close()
        service = nil
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        folder = nil
    }

    // MARK: - Shapes the tests stand on

    /// A UTC calendar, so a note's `YYYY-MM-DD` never depends on the
    /// machine's zone — the same shape AppModelTests keeps for its anchors.
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func engine() -> ObsidianSync {
        ObsidianSync(service: service!, calendar: utc)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// One person and one meeting, seeded through the service exactly as a
    /// record would have made them.
    @discardableResult
    private func seed(
        name: String = "Ada Lovelace",
        summary: String = "Weekly sync",
        roses: String = "",
        durationMin: Int64? = nil,
        channel: String? = nil,
        occurredAt: Date? = nil
    ) throws -> (Person, Meeting) {
        let person = try service!.createPerson(
            draft: PersonDraft(name: name, cadence: .weekly)
        )
        let meeting = try service!.createMeeting(
            draft: MeetingDraft(
                personId: person.id,
                occurredAt: occurredAt ?? date(2026, 3, 14),
                durationMin: durationMin,
                channel: channel,
                summary: summary,
                rosesMd: roses
            )
        )
        return (person, meeting)
    }

    /// Where the rule says a person's note for a day stands.
    private func noteURL(
        person: Person, day: String = "2026-03-14", suffix: String = ""
    ) -> URL {
        folder!
            .appendingPathComponent("One on Ones", isDirectory: true)
            .appendingPathComponent(ObsidianSync.sanitize(person.name), isDirectory: true)
            .appendingPathComponent("\(day)\(suffix).md", isDirectory: false)
    }

    private func readText(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - The path rule and the file contract

    func testARecordedMeetingLandsUnderPersonAndDate() throws {
        let (person, meeting) = try seed(roses: "Shipped the release")

        try engine().syncMeeting(id: meeting.id, previous: nil)

        let url = noteURL(person: person)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let written = try readText(url)
        XCTAssertTrue(written.hasPrefix("---\n"))
        XCTAssertTrue(written.contains("tom_meeting_id: \(meeting.id)"))
        XCTAssertTrue(written.contains("tags: [\"1:1\", \"person/ada-lovelace\"]"))
        XCTAssertTrue(written.contains("<!-- tom:start -->"))
        XCTAssertTrue(written.contains("# Ada Lovelace — [[2026-03-14]]"))
        XCTAssertTrue(written.contains("#person/ada-lovelace"))
        XCTAssertTrue(written.contains("*Weekly sync*"))
        XCTAssertTrue(written.contains("## Roses\n\nShipped the release"))
        XCTAssertTrue(written.hasSuffix("<!-- tom:end -->\n"))
        // Blank sections are omitted — the recap's rule.
        XCTAssertFalse(written.contains("## Thorns"))
        XCTAssertFalse(written.contains("## Help Needed"))
        XCTAssertFalse(written.contains("## Other Notes"))
    }

    /// The whole file TOM writes for a meeting it creates, byte for byte —
    /// the purity check's reference rendering, pinned.
    func testTheRenderedFileIsPinned() throws {
        let (person, meeting) = try seed(
            roses: "Shipped the release", durationMin: 30, channel: "video"
        )

        let expected = """
        ---
        title: "Ada Lovelace — 2026-03-14"
        person: "Ada Lovelace"
        date: 2026-03-14
        tags: ["1:1", "person/ada-lovelace"]
        tom_meeting_id: \(meeting.id)
        ---

        <!-- tom:start -->
        # Ada Lovelace — [[2026-03-14]]

        #person/ada-lovelace

        *Weekly sync*

        **Duration:** 30 min · **Channel:** video

        ## Roses

        Shipped the release

        <!-- tom:end -->

        """
        XCTAssertEqual(engine().render(meeting: meeting, person: person), expected)
    }

    func testNamesSanitizeIntoPathComponents() throws {
        // The two characters macOS paths cannot carry cleanly, and the blank
        // that falls back to a word naming the situation.
        XCTAssertEqual(ObsidianSync.sanitize("A/B:C"), "A-B-C")
        XCTAssertEqual(ObsidianSync.sanitize("  Ada Lovelace  "), "Ada Lovelace")
        XCTAssertEqual(ObsidianSync.sanitize("   "), "Unknown")

        // And the rule holds end to end: a name the path cannot carry lands
        // sanitized, not refused.
        let (_, meeting) = try seed(name: "A/B:C", roses: "Kept")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: folder!.appendingPathComponent("One on Ones/A-B-C/2026-03-14.md").path
            )
        )
    }

    /// The tag slug: the name's shape for the tag path, narrowed to what
    /// Obsidian tags carry — lowercase, runs of anything else collapsed to
    /// one `-`, trimmed, blank falling back to `unknown`.
    func testNamesSlugIntoTags() throws {
        XCTAssertEqual(ObsidianSync.tagSlug("Ada Lovelace"), "ada-lovelace")
        XCTAssertEqual(ObsidianSync.tagSlug("Paul O'Brien"), "paul-o-brien")
        XCTAssertEqual(ObsidianSync.tagSlug("A/B:C"), "a-b-c")
        XCTAssertEqual(ObsidianSync.tagSlug("Jean-Luc"), "jean-luc")
        XCTAssertEqual(ObsidianSync.tagSlug("-Ada-"), "ada")
        XCTAssertEqual(ObsidianSync.tagSlug("  "), "unknown")
        XCTAssertEqual(ObsidianSync.tagSlug("Müller"), "müller")
        // A kept dash meeting a collapsed run folds into it.
        XCTAssertEqual(ObsidianSync.tagSlug("Ada - Lovelace"), "ada-lovelace")
        XCTAssertEqual(ObsidianSync.tagSlug("a--b"), "a-b")
    }

    /// The small shapes the file is built from, pinned: the id's two stamp
    /// forms, line-exact so a longer id never substring-matches; the YAML
    /// scalar's escapes; the local day's format.
    func testTheSmallShapesHold() throws {
        XCTAssertEqual(ObsidianSync.claimedMeetingID("tom_meeting_id: 12\n"), 12)
        XCTAssertEqual(ObsidianSync.claimedMeetingID("<!-- tom:meeting 34 -->\n"), 34)
        XCTAssertEqual(ObsidianSync.claimedMeetingID("  tom_meeting_id: 5  \n"), 5)
        XCTAssertNil(ObsidianSync.claimedMeetingID("nothing here"))
        // Line-exact: 112 is its own claim, never a substring of 12's.
        XCTAssertEqual(ObsidianSync.claimedMeetingID("tom_meeting_id: 112"), 112)
        XCTAssertNotEqual(ObsidianSync.claimedMeetingID("tom_meeting_id: 112"), 12)

        XCTAssertEqual(
            ObsidianSync.yamlEscape("say \"hi\" \\ ok"), "say \\\"hi\\\" \\\\ ok"
        )
        XCTAssertEqual(
            ObsidianSync.dayString(for: date(2026, 3, 14), calendar: utc), "2026-03-14"
        )
    }

    // MARK: - The collision walk

    /// Two meetings, one person, one day: the second takes the suffixed
    /// file, and re-syncing the first still finds the first's own.
    func testSameDayMeetingsGetTheirOwnFiles() throws {
        let person = try service!.createPerson(
            draft: PersonDraft(name: "Ada Lovelace", cadence: .weekly)
        )
        let first = try service!.createMeeting(
            draft: MeetingDraft(
                personId: person.id, occurredAt: date(2026, 3, 14, hour: 9),
                summary: "Morning"
            )
        )
        let second = try service!.createMeeting(
            draft: MeetingDraft(
                personId: person.id, occurredAt: date(2026, 3, 14, hour: 15),
                summary: "Afternoon"
            )
        )

        try engine().syncMeeting(id: first.id, previous: nil)
        try engine().syncMeeting(id: second.id, previous: nil)

        let base = noteURL(person: person)
        let suffixed = noteURL(person: person, suffix: "-2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: suffixed.path))
        XCTAssertTrue(try readText(base).contains("tom_meeting_id: \(first.id)"))
        XCTAssertTrue(try readText(suffixed).contains("tom_meeting_id: \(second.id)"))

        // The first's own file is where it was, wherever the walk lands.
        try engine().syncMeeting(id: first.id, previous: nil)
        XCTAssertTrue(try readText(base).contains("tom_meeting_id: \(first.id)"))
        XCTAssertEqual(try engine().syncAll(), 2)
    }

    /// A file TOM did not create is adopted: the block is appended, nothing
    /// else touched, no frontmatter forced — and the adopted file's claim
    /// rides inside the block, so a re-sync rewrites its own block and a
    /// same-day sibling moves to the suffixed file instead.
    func testAMarkerlessFileIsAdoptedAndStamped() throws {
        let (person, meeting) = try seed(roses: "Kept")
        let url = noteURL(person: person)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try "My existing note.\n".write(to: url, atomically: true, encoding: .utf8)

        try engine().syncMeeting(id: meeting.id, previous: nil)

        let after = try readText(url)
        XCTAssertTrue(after.hasPrefix("My existing note.\n"))
        XCTAssertFalse(after.hasPrefix("---"))  // no frontmatter forced
        XCTAssertTrue(after.contains("<!-- tom:start -->"))
        XCTAssertTrue(after.contains(ObsidianSync.stamp(meeting.id)))
        XCTAssertTrue(after.contains("# Ada Lovelace — [[2026-03-14]]"))
        // The suffixed file does not exist: the adopted file is this day's.
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: noteURL(person: person, suffix: "-2").path)
        )

        // A re-sync rewrites the adopted file's own block and keeps the
        // user's writing.
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let resynced = try readText(url)
        XCTAssertTrue(resynced.hasPrefix("My existing note.\n"))
        XCTAssertTrue(resynced.contains(ObsidianSync.stamp(meeting.id)))

        // A same-day sibling moves to the suffixed file: the adopted file's
        // claim is this meeting's, not the sibling's.
        let sibling = try service!.createMeeting(
            draft: MeetingDraft(
                personId: person.id, occurredAt: date(2026, 3, 14, hour: 18),
                summary: "Evening"
            )
        )
        try engine().syncMeeting(id: sibling.id, previous: nil)
        let siblingURL = noteURL(person: person, suffix: "-2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingURL.path))
        XCTAssertTrue(try readText(siblingURL).contains("tom_meeting_id: \(sibling.id)"))
        XCTAssertTrue(try readText(url).contains(ObsidianSync.stamp(meeting.id)))
    }

    // MARK: - The marker rewrite's promise

    func testTheMarkerRewriteKeepsVaultWriting() throws {
        let (person, meeting) = try seed(roses: "First win")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)

        // The user writes under the block, in Obsidian.
        var contents = try readText(url)
        contents += "\nMy own follow-up thought.\n"
        try contents.write(to: url, atomically: true, encoding: .utf8)

        // Tom edits the meeting; the sync rewrites the block only.
        var edited = try service!.getMeeting(id: meeting.id)
        edited.rosesMd = "Second win"
        _ = try service!.updateMeeting(edited)
        try engine().syncMeeting(id: meeting.id, previous: meeting)

        let after = try readText(url)
        XCTAssertTrue(after.contains("## Roses\n\nSecond win"))
        XCTAssertFalse(after.contains("First win"))
        XCTAssertTrue(after.contains("My own follow-up thought."))
        XCTAssertTrue(after.hasPrefix("---\n"))  // the frontmatter stands
    }

    // MARK: - The moved-file rule

    func testAMovedMeetingDeletesItsOldFileOnlyWhilePure() throws {
        // A pure TOM file goes with the move…
        let (person, meeting) = try seed()
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let oldURL = noteURL(person: person)
        var moved = try service!.getMeeting(id: meeting.id)
        moved.occurredAt = date(2026, 3, 21)
        _ = try service!.updateMeeting(moved)

        try engine().syncMeeting(id: meeting.id, previous: meeting)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: noteURL(person: person, day: "2026-03-21").path
            )
        )

        // …a file the user has touched stays exactly where it is.
        let (touchedPerson, touchedMeeting) = try seed(name: "Grace Hopper")
        try engine().syncMeeting(id: touchedMeeting.id, previous: nil)
        let touchedURL = noteURL(person: touchedPerson)
        var contents = try readText(touchedURL)
        contents += "\nUser note.\n"
        try contents.write(to: touchedURL, atomically: true, encoding: .utf8)
        var movedTouched = try service!.getMeeting(id: touchedMeeting.id)
        movedTouched.occurredAt = date(2026, 3, 21)
        _ = try service!.updateMeeting(movedTouched)

        try engine().syncMeeting(id: touchedMeeting.id, previous: touchedMeeting)

        XCTAssertTrue(FileManager.default.fileExists(atPath: touchedURL.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: noteURL(person: touchedPerson, day: "2026-03-21").path
            )
        )
    }

    // MARK: - The bulk import

    func testSyncAllCountsEverySavedOneOnOne() throws {
        let ada = try service!.createPerson(
            draft: PersonDraft(name: "Ada Lovelace", cadence: .weekly)
        )
        let grace = try service!.createPerson(
            draft: PersonDraft(name: "Grace Hopper", cadence: .weekly)
        )
        _ = try service!.createMeeting(
            draft: MeetingDraft(
                personId: ada.id, occurredAt: date(2026, 3, 7), summary: "One"
            )
        )
        _ = try service!.createMeeting(
            draft: MeetingDraft(
                personId: ada.id, occurredAt: date(2026, 3, 14), summary: "Two"
            )
        )
        _ = try service!.createMeeting(
            draft: MeetingDraft(
                personId: grace.id, occurredAt: date(2026, 3, 10), summary: "Three"
            )
        )

        let engine = engine()
        XCTAssertEqual(try engine.syncAll(), 3)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: noteURL(person: ada, day: "2026-03-07").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: noteURL(person: grace, day: "2026-03-10").path
            )
        )

        // Idempotent: re-running rewrites the marked blocks and writes the
        // same count, touching nothing else.
        XCTAssertEqual(try engine.syncAll(), 3)
    }

    // MARK: - The off switch and the gone folder

    /// No folder chosen: the export is off, and both doors answer silence
    /// rather than a problem for a feature nobody turned on.
    func testNoFolderChosenIsSilence() throws {
        try service!.setObsidianFolder(nil)
        let (_, meeting) = try seed()

        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertEqual(try engine().syncAll(), 0)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: folder!.appendingPathComponent("One on Ones").path
            )
        )
    }

    /// The chosen folder gone is a published problem, not a directory TOM
    /// quietly recreates somewhere.
    func testTheChosenFolderGoneIsAPublishedProblem() throws {
        let (_, meeting) = try seed()
        try service!.setObsidianFolder(
            folder!.appendingPathComponent("gone").path
        )

        XCTAssertThrowsError(try engine().syncMeeting(id: meeting.id, previous: nil))
        XCTAssertThrowsError(try engine().syncAll())
        // Nothing was recreated under the missing folder.
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: folder!.appendingPathComponent("gone").path
            )
        )
    }

    // MARK: - The path and marker guards

    /// The two segments that walk out of any directory fall back like a
    /// blank does: a user-derived name never rides into a path as a
    /// traversal, and the rule holds end to end — a person named `..` lands
    /// under the word that names the situation, inside the vault.
    func testTraversalNamesCannotEscapeTheVault() throws {
        XCTAssertEqual(ObsidianSync.sanitize("."), "Unknown")
        XCTAssertEqual(ObsidianSync.sanitize(".."), "Unknown")
        XCTAssertEqual(ObsidianSync.sanitize(" .. "), "Unknown")

        let (_, meeting) = try seed(name: "..", roses: "Kept")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: folder!.appendingPathComponent("One on Ones/Unknown/2026-03-14.md").path
            )
        )
    }

    /// The resolved-path guard: a symlink the user planted where a person's
    /// folder would go points the walk — and every write it lands — out of
    /// the vault. The resolved path must stay under the chosen folder before
    /// any read or write, so the sync refuses and nothing lands outside.
    func testASymlinkedPersonDirectoryIsRefused() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("tom-obsidian-escape", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let oneOnOnes = folder!.appendingPathComponent("One on Ones", isDirectory: true)
        try FileManager.default.createDirectory(at: oneOnOnes, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: oneOnOnes.appendingPathComponent("Eve"), withDestinationURL: outside)

        let person = try service!.createPerson(
            draft: PersonDraft(name: "Eve", cadence: .weekly))
        let meeting = try service!.createMeeting(
            draft: MeetingDraft(
                personId: person.id, occurredAt: date(2026, 3, 14), summary: "s"))

        XCTAssertThrowsError(try engine().syncMeeting(id: meeting.id, previous: nil))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: outside.appendingPathComponent("2026-03-14.md").path))
    }

    /// The marker rule, unit: a block stands only on exactly one exact-line
    /// pair — a forged substring, a duplicated line, or an end before its
    /// start is no block, and a CRLF file keeps its block (a trailing
    /// carriage return is tolerated).
    func testTheMarkerLineRule() throws {
        let one = "head\n<!-- tom:start -->\nblock\n<!-- tom:end -->\ntail\n"
        let block = try XCTUnwrap(ObsidianSync.tomOwnedBlock(in: one))
        // The seams: what stands before and after the block, byte for byte —
        // the rewrite keeps both, never one break more or less.
        XCTAssertEqual(String(one[..<block.start]), "head\n")
        XCTAssertEqual(String(one[block.end...]), "tail\n")
        // A forged substring is no block.
        XCTAssertNil(ObsidianSync.tomOwnedBlock(in: "text <!-- tom:start --> here\n"))
        // A duplicated line is ambiguous, at either end.
        XCTAssertNil(ObsidianSync.tomOwnedBlock(
            in: "<!-- tom:start -->\na\n<!-- tom:start -->\nb\n<!-- tom:end -->\n"))
        XCTAssertNil(ObsidianSync.tomOwnedBlock(
            in: "<!-- tom:start -->\na\n<!-- tom:end -->\nb\n<!-- tom:end -->\n"))
        // An end before its start is no block.
        XCTAssertNil(ObsidianSync.tomOwnedBlock(in: "<!-- tom:end -->\n<!-- tom:start -->\n"))
        // No markers at all is no block — the adoption path's case.
        XCTAssertNil(ObsidianSync.tomOwnedBlock(in: "just text\n"))
        // CRLF: the carriage return is tolerated, the block stands.
        XCTAssertNotNil(ObsidianSync.tomOwnedBlock(
            in: "<!-- tom:start -->\r\nblock\r\n<!-- tom:end -->\r\n"))
    }

    /// The forgery's teeth: a file whose markers are forged, ambiguous, or
    /// substring-only is not Tom's to shape — the sync leaves it alone
    /// rather than reshape the wrong region of the user's writing.
    func testForgedMarkersLeaveTheNoteAlone() throws {
        let (person, meeting) = try seed(roses: "Kept")
        let url = noteURL(person: person)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        // A forged pair standing as exact lines, with no TOM block of its
        // own: the note is left alone, byte for byte.
        let forgedPair = """
        My note.
        <!-- tom:start -->
        user writing here
        <!-- tom:end -->
        More writing.
        """
        try forgedPair.write(to: url, atomically: true, encoding: .utf8)
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertEqual(try readText(url), forgedPair)

        // A forged substring (not standing as its own line): likewise.
        let forgedInline = "Inline <!-- tom:start --> text.\n"
        try forgedInline.write(to: url, atomically: true, encoding: .utf8)
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertEqual(try readText(url), forgedInline)

        // A duplicated start line: ambiguous, likewise.
        let doubled = "<!-- tom:start -->\na\n<!-- tom:start -->\nb\n<!-- tom:end -->\n"
        try doubled.write(to: url, atomically: true, encoding: .utf8)
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertEqual(try readText(url), doubled)
    }

    /// The escape's teeth: a note field carrying the markers verbatim can
    /// never forge a block boundary — the rendered block escapes them, the
    /// file still carries exactly one exact-line pair, and the re-sync
    /// rewrites its own block instead of reading a forgery.
    func testDelimitersInNoteFieldsCannotForgeBoundaries() throws {
        let (person, meeting) = try seed(roses: "before\n<!-- tom:end -->\nafter")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)
        let written = try readText(url)

        // Exactly one exact-line end marker remains — TOM's own. The forged
        // line inside the block rides the zero-width escape and never
        // stands exact.
        let endLines = written.split(separator: "\n").filter { $0 == ObsidianSync.markerEnd }
        XCTAssertEqual(endLines.count, 1)
        XCTAssertTrue(written.contains("before"))
        XCTAssertTrue(written.contains("after"))

        // The re-sync rewrites the block and keeps the file whole.
        try engine().syncMeeting(id: meeting.id, previous: nil)
        XCTAssertEqual(try readText(url), written)
    }

    /// The move's order: the destination writes FIRST, so a refused
    /// destination leaves the old file intact. A conflict at the new path,
    /// or a new-path note the ownership rule leaves alone, never deletes
    /// the only copy of the meeting — the delete lands only after the
    /// destination write succeeds.
    func testAMoveWhoseDestinationIsRefusedKeepsTheOldNote() throws {
        let (person, meeting) = try seed(roses: "Kept")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let oldURL = noteURL(person: person)
        var moved = try service!.getMeeting(id: meeting.id)
        moved.occurredAt = date(2026, 3, 21)
        _ = try service!.updateMeeting(moved)

        // A conflict at the destination: the file there changed between
        // the merge's read and the write. The refusal must leave the old
        // note standing.
        var reads = 0
        let raced = ObsidianSync(service: service!, calendar: utc) { _ in
            reads += 1
            return reads == 1 ? "" : "An intervening edit.\n"
        }
        let message = tomErrorMessage {
            try raced.syncMeeting(id: meeting.id, previous: meeting)
        }
        XCTAssertTrue(message?.contains("changed on disk") ?? false, message ?? "")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: oldURL.path),
            "a refused destination deleted the old note")

        // And the other refusal: a destination the ownership rule leaves
        // alone — forged markers, no claim of this meeting — writes
        // nothing, and the old note still stands.
        let destination = noteURL(person: person, day: "2026-03-21")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let forged = "My note.\n<!-- tom:start -->\nuser writing\n<!-- tom:end -->\n"
        try forged.write(to: destination, atomically: true, encoding: .utf8)

        try engine().syncMeeting(id: meeting.id, previous: meeting)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: oldURL.path),
            "a left-alone destination deleted the old note")
        XCTAssertEqual(try readText(destination), forged)
    }

    /// The no-follow promise for candidate files: a symlink the user
    /// planted where a note would stand is never read through, followed,
    /// or written through — the walk leaves it exactly where it is and the
    /// meeting lands on the next free file, while the target outside the
    /// vault is untouched.
    func testASymlinkedCandidateFileIsNeitherReadNorWrittenThrough() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("tom-obsidian-escape-file", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = outside.appendingPathComponent("target.md")
        try "Secret user writing.\n".write(to: target, atomically: true, encoding: .utf8)

        let (person, meeting) = try seed(roses: "Kept")
        let url = noteURL(person: person)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)

        try engine().syncMeeting(id: meeting.id, previous: nil)

        // The symlink stands: never followed, never replaced, never
        // written through — its target still holds exactly what it held.
        XCTAssertTrue(ObsidianSync.isSymbolicLink(url))
        XCTAssertEqual(try readText(target), "Secret user writing.\n")
        // The meeting landed on the next free file instead.
        let landed = noteURL(person: person, suffix: "-2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: landed.path))
        XCTAssertTrue(try readText(landed).contains("tom_meeting_id: \(meeting.id)"))
    }

    /// Canonically equivalent Unicode is not the same bytes: a file that
    /// changed only by normalization — NFC versus NFD — counts as changed
    /// for the conflict guard, and is not pure TOM output for the
    /// moved-file rule, so neither clobbers nor deletes it. String
    /// equality reads the two spellings equal as Characters; both guards
    /// compare raw bytes instead.
    func testNormalizationOnlyChangesCountAsChanged() throws {
        // The conflict guard, over the read seam: the merge's read answers
        // the file's own (decomposed) spelling, the re-read the composed
        // spelling of the same text — equal as Characters, not as bytes,
        // so the write is refused and the file stands.
        let (person, meeting) = try seed(roses: "Cafe\u{301} shipped")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)
        let asWritten = try readText(url)
        let composed = asWritten.precomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Data(asWritten.utf8), Data(composed.utf8))

        var reads = 0
        let raced = ObsidianSync(service: service!, calendar: utc) { _ in
            reads += 1
            return reads == 1 ? asWritten : composed
        }
        let message = tomErrorMessage {
            try raced.syncMeeting(id: meeting.id, previous: nil)
        }
        XCTAssertTrue(message?.contains("changed on disk") ?? false, message ?? "")
        XCTAssertEqual(try readText(url), asWritten)

        // The moved-file rule: the old file, touched into the other
        // normalization, is not pure TOM output — the move keeps it.
        let (grace, graceMeeting) = try seed(name: "Grace Hopper", roses: "Cre\u{301}me shipped")
        try engine().syncMeeting(id: graceMeeting.id, previous: nil)
        let graceURL = noteURL(person: grace)
        let otherSpelling = try readText(graceURL).precomposedStringWithCanonicalMapping
        try otherSpelling.write(to: graceURL, atomically: true, encoding: .utf8)
        var movedGrace = try service!.getMeeting(id: graceMeeting.id)
        movedGrace.occurredAt = date(2026, 3, 21)
        _ = try service!.updateMeeting(movedGrace)

        try engine().syncMeeting(id: graceMeeting.id, previous: graceMeeting)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: graceURL.path),
            "a normalization-only edit was deleted as pure TOM output")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: noteURL(person: grace, day: "2026-03-21").path))
    }

    /// A time-only edit on the same day: the note's file is the same file,
    /// and the write lands on it. The old-note rule must not mistake the
    /// file just written for the old note — its bytes are now TOM's own
    /// rendering, and a purity check reading them would delete the
    /// meeting's only file. The note stays, with the new rendering, and no
    /// second file is minted.
    func testATimeOnlyEditKeepsTheNoteInPlace() throws {
        let (person, meeting) = try seed(roses: "Shipped the release")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)

        // The time moves; the day does not — the file stays the same file.
        var moved = try service!.getMeeting(id: meeting.id)
        moved.occurredAt = date(2026, 3, 14, hour: 15)
        _ = try service!.updateMeeting(moved)

        try engine().syncMeeting(id: meeting.id, previous: meeting)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path),
            "a time-only edit deleted the note it had just written")
        let written = try readText(url)
        XCTAssertTrue(written.contains("tom_meeting_id: \(meeting.id)"))
        XCTAssertTrue(written.contains("## Roses\n\nShipped the release"))
        // Exactly one file for the day — the edit minted no second note.
        let dayFiles = try FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("2026-03-14") }
        XCTAssertEqual(dayFiles.count, 1)
    }

    /// An unreadable file is a refusal, never an empty file to overwrite:
    /// the read that feeds the merge tells absence from unreadable, and a
    /// note that stands but cannot be read is left exactly where it is.
    func testAnUnreadableNoteIsRefusedNotOverwritten() throws {
        let (person, meeting) = try seed(roses: "Kept")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)
        let original = try readText(url)

        // The file stands, but every read of it fails — whatever the reason
        // (permissions, a fault below), the merge refuses rather than
        // reading the refusal as an empty file.
        let raced = ObsidianSync(service: service!, calendar: utc) { _ in
            throw TomError(message: "permission denied")
        }
        let message = tomErrorMessage {
            try raced.syncMeeting(id: meeting.id, previous: nil)
        }
        XCTAssertTrue(message?.contains("could not be read") ?? false, message ?? "")
        XCTAssertEqual(try readText(url), original)
    }

    /// The conflict guard: the read that produced the merge must still be the
    /// file at the write. The read seam stages the race — the first read
    /// answers the file as it stands, the second an edit that landed in
    /// between — and the write is skipped with the conflict reported, the
    /// note left alone on disk.
    func testAFileChangedSinceTheReadIsSkippedAndReported() throws {
        let (person, meeting) = try seed(roses: "Kept")
        try engine().syncMeeting(id: meeting.id, previous: nil)
        let url = noteURL(person: person)
        let original = try readText(url)

        var reads = 0
        let raced = ObsidianSync(service: service!, calendar: utc) { _ in
            reads += 1
            return reads == 1 ? original : original + "\nAn intervening edit.\n"
        }
        let message = tomErrorMessage {
            try raced.syncMeeting(id: meeting.id, previous: nil)
        }
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("changed on disk") ?? false, message ?? "")
        // The note was left alone: the disk still holds what it held.
        XCTAssertEqual(try readText(url), original)
        XCTAssertEqual(reads, 2)
    }
}
