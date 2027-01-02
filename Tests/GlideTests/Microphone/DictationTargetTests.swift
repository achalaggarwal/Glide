import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Glide

extension DictationTarget {
    // Most speech tests use an in-memory synchronous field instead of AppKit.
    init(isCurrent: @escaping () -> Bool, insert: @escaping (String) -> Bool) {
        self.init(isCurrent: isCurrent) { text, allowed, complete in
            complete(allowed() && insert(text))
        }
    }

    fileprivate func insertAndWait(_ text: String, trailingSpace: Bool = false) -> Bool {
        let finished = XCTestExpectation(description: "Insertion completed")
        var result: Bool?
        insert(text, trailingSpace: trailingSpace) { result = $0; finished.fulfill() }
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 2), .completed)
        return result == true
    }
}

/// Use private pasteboards and collect events without posting to any app.
final class DictationTargetTests: XCTestCase {
    func testSpotlightOwnsBothPasteEventsWhileAppBehindItStaysActive() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let spotlight: pid_t = 202
        var recipients: [pid_t] = []
        var events: [CGEventType] = []
        let target = try XCTUnwrap(DictationTarget.capture(
            clipboard: ClipboardWriter { board }, allowed: { true }, keyboardOwner: { spotlight }
        ) { event, pid in
            XCTAssertEqual(board.string(forType: .string), "Find this")
            recipients.append(pid)
            events.append(event.type)
        })
        XCTAssertTrue(target.insertAndWait("Find this"))
        XCTAssertEqual(recipients, [spotlight, spotlight])
        XCTAssertEqual(events, [.keyDown, .keyUp])
    }

    func testChangingKeyboardOwnerDoesNotPasteIntoAnotherProcess() throws {
        let app: pid_t = 101, spotlight: pid_t = 202
        let cases: [(pid_t, pid_t?)] = [(spotlight, app), (app, spotlight), (spotlight, nil), (spotlight, 303)]
        for (start, end) in cases {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let before = board.changeCount
            var owner: pid_t? = start
            let target = try XCTUnwrap(DictationTarget.capture(
                clipboard: ClipboardWriter { board }, allowed: { true }, keyboardOwner: { owner }
            ) { _, _ in XCTFail("The original owner lost keyboard focus") })
            owner = end
            XCTAssertFalse(target.insertAndWait("Private search"))
            XCTAssertEqual(board.changeCount, before)
        }
    }

    func testSpotlightClosesDuringClipboardWrite() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let target = try XCTUnwrap(DictationTarget.capture(
            clipboard: ClipboardWriter { board }, allowed: { true }, keyboardOwner: { board.changeCount == before ? 202 : 101 }
        ) { _, _ in XCTFail("Never fall back to the app beneath Spotlight") })
        XCTAssertFalse(target.insertAndWait("Find this"))
        XCTAssertEqual(board.string(forType: .string), "Find this")
    }

    func testCaptureRequiresKnownOwnerAndPasteStillRequiresAuthorization() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        var allowed = true
        func capture(_ owner: pid_t?) -> DictationTarget? {
            DictationTarget.capture(clipboard: ClipboardWriter { board }, allowed: { allowed }, keyboardOwner: { owner }) {
                _, _ in XCTFail("Paste must stay blocked")
            }
        }
        XCTAssertNil(capture(nil))
        XCTAssertNil(capture(0))
        XCTAssertNil(capture(-1))
        let target = try XCTUnwrap(capture(101))
        allowed = false
        XCTAssertNil(capture(101))
        XCTAssertFalse(target.insertAndWait("Private search"))
        XCTAssertEqual(board.changeCount, before)
    }

    func testInsertRechecksFocusAndNeverRetries() {
        var focused = true
        var attempts = 0
        let target = DictationTarget(isCurrent: { focused }, insert: { _ in
            attempts += 1
            return false
        })
        XCTAssertTrue(target.isCurrent)
        focused = false
        XCTAssertFalse(target.insertAndWait("stale result"))
        XCTAssertEqual(attempts, 0)
        focused = true
        XCTAssertFalse(target.insertAndWait("declined"))
        XCTAssertEqual(attempts, 1)
    }

    func testOnlyDictatedTextIsInserted() {
        var written: [String] = []
        let target = DictationTarget(isCurrent: { true }, insert: {
            written.append($0)
            return true
        })
        XCTAssertFalse(target.insertAndWait(" \r\t\n"))
        XCTAssertFalse(target.insertAndWait("test\u{1b}"))
        XCTAssertTrue(target.insertAndWait("  Café\t👩🏽‍💻\r\nこんにちは!\n"))
        XCTAssertEqual(written, ["Café 👩🏽‍💻 こんにちは!"])
    }

    func testFullHoldIsOnTheClipboardBeforeOneCommandVWithoutSubmit() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var events: [CGEvent] = []
        var pasted: [String?] = []
        let target = DictationTarget.pasteTarget(clipboard: ClipboardWriter { board }, isCurrent: { true }) { event in
            events.append(event)
            if event.type == .keyDown { pasted.append(board.string(forType: .string)) }
        }
        XCTAssertTrue(target.insertAndWait("  Café\n☕️   Second phrase.  ", trailingSpace: true))
        XCTAssertEqual(pasted, ["Café ☕️ Second phrase. "])
        XCTAssertEqual(board.string(forType: .string), "Café ☕️ Second phrase. ")
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
        XCTAssertTrue(events.allSatisfy {
            $0.flags == .maskCommand && $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V)
        })
    }

    func testInactiveAppLeavesClipboardAndKeyboardUntouched() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setString("Previous copy", forType: .string))
        let before = board.changeCount
        let target = DictationTarget.pasteTarget(clipboard: ClipboardWriter { board }, isCurrent: { false }) { _ in XCTFail() }
        XCTAssertFalse(target.insertAndWait("Stale result"))
        XCTAssertEqual(board.changeCount, before)
        XCTAssertEqual(board.string(forType: .string), "Previous copy")
    }

    func testApplicationChangeDuringClipboardWriteCancelsPaste() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let target = DictationTarget.pasteTarget(clipboard: ClipboardWriter { board }, isCurrent: {
            board.changeCount == before
        }) { _ in XCTFail("Never paste into a newly activated app") }
        XCTAssertFalse(target.insertAndWait("Final phrase"))
        XCTAssertEqual(board.string(forType: .string), "Final phrase")
    }
}
