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
                fields: [MeetingField(key: "roses", label: "Roses", email: true, value: roses)]
            )
        )
        return (person, meeting)
    }

    /// Where the rule says a person's note for a day stands.
    private func noteURL(
        person: Person, day: String = "2026-03-14", suffix: String = ""
    ) -> URL {
        folder!
            .appendingPathComponent("1:1", isDirectory: true)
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
                atPath: folder!.appendingPathComponent("1:1/A-B-C/2026-03-14.md").path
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
        if let idx = edited.fields.firstIndex(where: { $0.key == "roses" }) {
            edited.fields[idx].value = "Second win"
        }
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
                atPath: folder!.appendingPathComponent("1:1").path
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
}
