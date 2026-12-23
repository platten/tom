import XCTest

@testable import TomKit
@testable import TomKitUI

/// The shell's two guarded doors: the backup read's regular-file-and-cap
/// gate ahead of the main-actor validation, and the vault choice's
/// bookmark-and-path pairing (a failed bookmark aborts the switch; a failed
/// path store puts the bookmark back so the two never stand mismatched).
@MainActor
final class TomRootViewTests: XCTestCase {
    private var directory: URL?
    private var service: TomService?

    override func setUpWithError() throws {
        try skipUnlessBridgeBuilt()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tom-root-view-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory!, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        service?.close()
        service = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        UserDefaults.standard.removeObject(forKey: ObsidianSync.bookmarkDefaultsKey)
    }

    // MARK: - The backup read's gate

    func testARegularFileReadsAndItsTextIsTheFile() throws {
        let file = directory!.appendingPathComponent("backup.json")
        try #"{"ok":true}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try TomRootView.readBackup(file), #"{"ok":true}"#)
    }

    func testANonRegularFileIsRefusedBeforeAnyRead() throws {
        // A directory is not a regular file: the refusal lands before the
        // read, and the sentence names the rule.
        let message = tomErrorMessage {
            _ = try TomRootView.readBackup(directory!)
        }
        XCTAssertEqual(
            message, "The backup is not a regular file — pick the backup file itself")
    }

    func testAnOversizedFileIsRefusedBeforeTheRead() throws {
        // The cap stands ahead of the read: a file over the cap never becomes
        // an unbounded load, whatever its kind.
        let file = directory!.appendingPathComponent("huge.json")
        try Data(repeating: 0x41, count: 100).write(to: file)
        let message = tomErrorMessage {
            _ = try TomRootView.readBackup(file, maxBytes: 50)
        }
        XCTAssertEqual(
            message, "The backup is too large to be a TOM backup — nothing was read")
    }

    func testANonUTF8BackupIsRefused() throws {
        let file = directory!.appendingPathComponent("bad.json")
        try Data([0xFF, 0xFE, 0xFF]).write(to: file)
        let message = tomErrorMessage {
            _ = try TomRootView.readBackup(file)
        }
        XCTAssertEqual(message, "The backup's bytes are not valid UTF-8")
    }

    // MARK: - The vault choice's pairing

    /// A model on a fresh in-memory service, with the bookmark key cleared so
    /// a stale grant from an older run cannot shadow the choice under test.
    private func makeModel() throws -> AppModel {
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        self.service = service
        UserDefaults.standard.removeObject(forKey: ObsidianSync.bookmarkDefaultsKey)
        return AppModel(bridge: bridge, service: service, obsidianSync: FakeObsidianSync())
    }

    func testTheChoiceStoresPathAndBookmarkTogether() throws {
        let model = try makeModel()
        try TomRootView.storeObsidianChoice(model: model, url: directory!)
        // Both halves stand: the path, and a bookmark that resolves to it.
        XCTAssertEqual(try model.service.obsidianFolder(), directory!.path)
        let bookmark = try XCTUnwrap(
            UserDefaults.standard.data(forKey: ObsidianSync.bookmarkDefaultsKey))
        var stale = false
        let resolved = try URL(
            resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
            bookmarkDataIsStale: &stale)
        XCTAssertFalse(stale)
        XCTAssertEqual(
            resolved.resolvingSymlinksInPath().standardized.path,
            directory!.resolvingSymlinksInPath().standardized.path)
    }

    /// The abort rule: a choice that cannot be stored leaves the previous one
    /// standing as one pair — the new path never rides with the old bookmark.
    /// A folder path the bookmark will not carry (a path that does not exist)
    /// is the shape that forces the failure, and the store must not half-land.
    func testAFailedStoreLeavesThePreviousChoiceIntact() throws {
        let model = try makeModel()
        // Plant a known-good first choice.
        try TomRootView.storeObsidianChoice(model: model, url: directory!)
        let firstPath = try model.service.obsidianFolder()
        let firstBookmark = try XCTUnwrap(
            UserDefaults.standard.data(forKey: ObsidianSync.bookmarkDefaultsKey))

        // A second choice whose bookmark cannot be made: a path on a volume
        // that does not exist answers no bookmark, so the store aborts and the
        // first pair stands untouched.
        let impossible = URL(fileURLWithPath: "/definitely/not/a/real/vault")
        XCTAssertThrowsError(try TomRootView.storeObsidianChoice(model: model, url: impossible))
        XCTAssertEqual(try model.service.obsidianFolder(), firstPath)
        XCTAssertEqual(
            UserDefaults.standard.data(forKey: ObsidianSync.bookmarkDefaultsKey), firstBookmark)
    }
}
