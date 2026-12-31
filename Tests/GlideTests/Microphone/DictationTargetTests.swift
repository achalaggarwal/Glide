import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Glide

/// Use private pasteboards and collect events without posting to any app.
final class DictationTargetTests: XCTestCase {
    func testInsertRechecksFocusAndNeverRetries() {
        var focused = true
        var attempts = 0
        let target = DictationTarget(isCurrent: { focused }, insert: { _ in
            attempts += 1
            return false
        })
        XCTAssertTrue(target.isCurrent)
        focused = false
        XCTAssertFalse(target.insert("stale result"))
        XCTAssertEqual(attempts, 0)
        focused = true
        XCTAssertFalse(target.insert("declined"))
        XCTAssertEqual(attempts, 1)
    }

    func testOnlyDictatedTextIsInserted() {
        var written: [String] = []
        let target = DictationTarget(isCurrent: { true }, insert: {
            written.append($0)
            return true
        })
        XCTAssertFalse(target.insert(" \r\t\n"))
        XCTAssertFalse(target.insert("test\u{1b}"))
        XCTAssertTrue(target.insert("  Café\t👩🏽‍💻\r\nこんにちは!\n"))
        XCTAssertEqual(written, ["Café 👩🏽‍💻 こんにちは!"])
    }

    func testEachPhraseIsOnTheClipboardBeforeOneCommandVWithoutSubmit() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var events: [CGEvent] = []
        var pasted: [String?] = []
        let target = DictationTarget.pasteTarget(board: board, isCurrent: { true }) { event in
            events.append(event)
            if event.type == .keyDown { pasted.append(board.string(forType: .string)) }
        }
        XCTAssertTrue(target.insert("  Café\n☕️  "))
        XCTAssertTrue(target.insert("Second phrase.", separate: true))
        XCTAssertEqual(pasted, ["Café ☕️", " Second phrase."])
        XCTAssertEqual(board.string(forType: .string), " Second phrase.")
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp, .keyDown, .keyUp])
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
        let target = DictationTarget.pasteTarget(board: board, isCurrent: { false }) { _ in XCTFail() }
        XCTAssertFalse(target.insert("Stale result"))
        XCTAssertEqual(board.changeCount, before)
        XCTAssertEqual(board.string(forType: .string), "Previous copy")
    }

    func testApplicationChangeDuringClipboardWriteCancelsPaste() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let target = DictationTarget.pasteTarget(board: board, isCurrent: {
            board.changeCount == before
        }) { _ in XCTFail("Never paste into a newly activated app") }
        XCTAssertFalse(target.insert("Final phrase"))
        XCTAssertEqual(board.string(forType: .string), "Final phrase")
    }
}
