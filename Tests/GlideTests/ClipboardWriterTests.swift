import AppKit
import GlideCore
import XCTest
@testable import Glide

final class ClipboardWriterTests: XCTestCase {
    private func waitForWorker(_ writer: ClipboardWriter) {
        let returned = expectation(for: NSPredicate { _, _ in !writer.busy }, evaluatedWith: nil)
        wait(for: [returned], timeout: 2)
    }

    func testStalledClipboardKeepsHistoryRejectsBacklogAndNeverPastesLate() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let previous = board.changeCount
        let stalled = expectation(description: "Clipboard request started")
        let release = DispatchSemaphore(value: 0)
        var first = true
        let writer = ClipboardWriter(timeout: .milliseconds(100)) {
            XCTAssertFalse(Thread.isMainThread)
            if first {
                first = false
                stalled.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
            }
            return board
        }
        let target = DictationTarget.pasteTarget(clipboard: writer, isCurrent: { true }) { _ in
            XCTFail("An expired dictation must never issue a paste")
        }
        let engine = DictationEngine(available: { true }, capture: { target }) { _, _, done in
            done(.success("Saved words."))
        }
        let hold = DictationHold()
        let mic = SiriMicrophone(recognizer: engine) { _ in hold }
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        let remote = RemoteIdentity(product: RemoteModel.a2540.rawValue, identifier: "fixture")
        mic.remoteChanged(remote)
        mic.edge(down: true, destination: .dictation, product: remote.product)
        hold.emit(.dictationFrame([1, 2], level: 0.2))
        hold.emit(.released)
        hold.emit(.cleanup(true))
        XCTAssertEqual(history, ["Saved words."])
        XCTAssertEqual(hold.stops, 1)
        XCTAssertFalse(mic.cleanupPending)
        let expired = expectation(for: NSPredicate { _, _ in mic.status == .failed("Paste unavailable") },
                                  evaluatedWith: nil)
        wait(for: [stalled, expired], timeout: 2)
        XCTAssertFalse(mic.isDictating)
        var rejected = false
        writer.write("Another request") { rejected = !$0 }
        XCTAssertTrue(rejected)
        release.signal()
        waitForWorker(writer)
        XCTAssertEqual(board.changeCount, previous)
        XCTAssertEqual(history, ["Saved words."])
        let copied = expectation(description: "New copy after recovery")
        writer.write("New copy") { success in
            XCTAssertTrue(success)
            copied.fulfill()
        }
        wait(for: [copied], timeout: 1)
        XCTAssertEqual(board.string(forType: .string), "New copy")
    }

    func testCancellationDuringSecondCheckSuppressesWriteAndReply() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let previous = board.changeCount
        let writing = expectation(description: "About to write")
        let release = DispatchSemaphore(value: 0)
        var lookups = 0
        let writer = ClipboardWriter {
            lookups += 1
            if lookups == 2 {
                writing.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
            }
            return board
        }
        writer.write("Cancelled") { _ in XCTFail("Quit cancelled the request") }
        wait(for: [writing], timeout: 1)
        writer.cancel()
        release.signal()
        waitForWorker(writer)
        XCTAssertEqual(board.changeCount, previous)
    }

    func testSwitchDuringSlowWriteRevokesThePendingDictation() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let writing = expectation(description: "Ready to write")
        let release = DispatchSemaphore(value: 0)
        var lookups = 0
        let writer = ClipboardWriter {
            lookups += 1
            if lookups == 2 {
                writing.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
            }
            return board
        }
        let target = DictationTarget.pasteTarget(clipboard: writer, isCurrent: { true }) { _ in XCTFail() }
        let engine = DictationEngine(available: { true }, capture: { target }) { _, _, done in
            done(.success("Private words."))
        }
        let hold = DictationHold()
        let mic = SiriMicrophone(recognizer: engine) { _ in hold }
        let remote = RemoteIdentity(product: RemoteModel.a2540.rawValue, identifier: "fixture")
        mic.remoteChanged(remote)
        mic.edge(down: true, destination: .dictation, product: remote.product)
        hold.emit(.dictationFrame([3, 4], level: 0.5))
        hold.emit(.released)
        hold.emit(.cleanup(true))
        wait(for: [writing], timeout: 1)
        mic.cancelDictation()
        release.signal()
        waitForWorker(writer)
        XCTAssertEqual(board.changeCount, before)
        XCTAssertFalse(mic.isDictating)
    }

    func testCopyDuringFocusCheckAfterWriteCannotBePasted() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let target = DictationTarget.pasteTarget(clipboard: ClipboardWriter { board }, isCurrent: {
            if board.changeCount == before + 1 {
                board.clearContents()
                XCTAssertTrue(board.setString("Newer copy", forType: .string))
            }
            return true
        }) { _ in XCTFail("Never send another app’s copy") }
        let done = expectation(description: "Clipboard ownership changed")
        target.insert("Original text") { success in
            XCTAssertFalse(success)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(board.string(forType: .string), "Newer copy")
    }

    func testConcurrentCopyWinsAndFocusLossBeforeWriteCancelsPaste() {
        for focusLost in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var current = true
            let writer = ClipboardWriter { board }
            let target = DictationTarget.pasteTarget(clipboard: writer, isCurrent: { current }) { _ in XCTFail() }
            let done = expectation(description: "Stale write rejected")
            target.insert("Stale text", active: {
                if writer.busy && !focusLost {
                    board.clearContents()
                    XCTAssertTrue(board.setString("Newer copy", forType: .string))
                }
                return true
            }) { success in
                XCTAssertFalse(success)
                done.fulfill()
            }
            current = !focusLost
            wait(for: [done], timeout: 2)
            XCTAssertEqual(board.string(forType: .string), focusLost ? nil : "Newer copy")
        }
    }
}
