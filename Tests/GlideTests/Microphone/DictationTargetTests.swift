import AppKit
import XCTest
@testable import Glide

/// All focus queries and writes are simulated. No Accessibility permission
/// or foreground app is required.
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

    func testRejectsSecureDisabledReadOnlyAndAmbiguousTargets() {
        typealias Method = DictationTarget.Method
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole] {
            XCTAssertEqual(Method(role: role, subrole: nil, enabled: true, writableSelection: true,
                                  writableValue: true, hasRange: true), .replaceSelection)
            XCTAssertEqual(Method(role: role, subrole: nil, enabled: true, writableSelection: false,
                                  writableValue: true, hasRange: true), .type)
            XCTAssertNil(Method(role: role, subrole: kAXSecureTextFieldSubrole, enabled: true,
                                writableSelection: true, writableValue: true, hasRange: true))
            XCTAssertNil(Method(role: role, subrole: nil, enabled: false, writableSelection: true,
                                writableValue: true, hasRange: true))
            XCTAssertNil(Method(role: role, subrole: nil, enabled: true, writableSelection: false,
                                writableValue: false, hasRange: true))
            XCTAssertNil(Method(role: role, subrole: nil, enabled: true, writableSelection: false,
                                writableValue: true, hasRange: false))
        }
        for role in [kAXStaticTextRole, kAXButtonRole, "AXWebArea", kAXGroupRole] {
            XCTAssertNil(Method(role: role, subrole: nil, enabled: true, writableSelection: true,
                                writableValue: true, hasRange: true))
        }
    }

    func testTypingStopsBetweenChunksWhenFocusChanges() {
        var events: [CGEvent] = []
        let complete = DictationTarget.type(String(repeating: "a", count: 64),
                                             isCurrent: { events.isEmpty }, post: { events.append($0) })
        XCTAssertFalse(complete)
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
        XCTAssertTrue(events.allSatisfy { $0.flags.isEmpty })
    }
}
