import XCTest
@testable import Glide

final class TranscriptionHistoryTests: XCTestCase {
    private let files = FileManager.default
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    override func tearDown() {
        try? files.removeItem(at: directory)
        super.tearDown()
    }

    func testFinishedTextPersistsNewestFirstAndDeletionUsesIdentity() throws {
        let history = TranscriptionHistory(directory: directory)
        history.record(" \t\n")
        XCTAssertFalse(files.fileExists(atPath: directory.path))
        history.record("Same sentence.")
        let first = try XCTUnwrap(history.entries.first)
        history.record("A second line.\nDon’t lose punctuation.")
        history.record(first.text)
        XCTAssertNil(history.error)
        XCTAssertEqual(history.entries.count, 3)
        XCTAssertEqual(history.entries.last, first)
        XCTAssertNotEqual(history.entries.first?.id, first.id)

        let reopened = TranscriptionHistory(directory: directory)
        XCTAssertEqual(reopened.entries, history.entries)
        reopened.remove(first)
        XCTAssertNil(reopened.error)
        XCTAssertEqual(TranscriptionHistory(directory: directory).entries, Array(history.entries.dropLast()))
    }

    func testPrivateStorageContainsOnlyTextDateAndID() throws {
        let history = TranscriptionHistory(directory: directory)
        history.record("Synthetic entry.")
        let names = try files.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.count, 1)
        let file = directory.appending(path: try XCTUnwrap(names.first))
        XCTAssertEqual(try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["id", "date", "text"])
    }

    func testUnreadableEntryDoesNotDestroyOtherHistory() throws {
        let history = TranscriptionHistory(directory: directory)
        history.record("Preserve this.")
        let damaged = directory.appending(path: UUID().uuidString + ".json")
        try Data("broken".utf8).write(to: damaged)
        let reopened = TranscriptionHistory(directory: directory)
        XCTAssertNotNil(reopened.error)
        XCTAssertEqual(reopened.entries, history.entries)
        reopened.record("Still writable.")
        XCTAssertEqual(TranscriptionHistory(directory: directory).entries, reopened.entries)
        XCTAssertEqual(try Data(contentsOf: damaged), Data("broken".utf8))
    }

    func testFailedSaveDoesNotClaimSuccessOrReplaceExistingFile() throws {
        let bytes = Data("occupied".utf8)
        try bytes.write(to: directory)
        let history = TranscriptionHistory(directory: directory)
        history.record("No destination.")
        XCTAssertNotNil(history.error)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: directory), bytes)
    }
}
