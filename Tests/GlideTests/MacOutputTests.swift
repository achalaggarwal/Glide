import AppKit
import GlideCore
import XCTest
@testable import Glide

/// Inspect real Quartz events in memory. Nothing is posted to the user's session.
final class MacOutputTests: XCTestCase {
    private var events: [CGEvent] = []
    private var position = CGPoint(x: -500, y: -60)
    private lazy var output = MacOutput(cursor: { [unowned self] in position },
                                        post: { [unowned self] in events.append($0) })

    // Virtual key codes and the generic + device-specific Quartz flags.
    private let sides: [(left: UInt16, right: UInt16, generic: UInt64, leftFlags: UInt64, rightFlags: UInt64)] = [
        (55, 54, 0x100000, 0x100008, 0x100010), // Command
        (58, 61, 0x080000, 0x080020, 0x080040)  // Option
    ]

    private func assertKeys(_ expected: [(CGEventType, UInt16, UInt64)],
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(events.map(\.type), expected.map { $0.0 }, file: file, line: line)
        XCTAssertEqual(events.map { $0.getIntegerValueField(.keyboardEventKeycode) },
                       expected.map { Int64($0.1) }, file: file, line: line)
        XCTAssertEqual(events.map { $0.flags.rawValue }, expected.map { $0.2 }, file: file, line: line)
        events.removeAll()
    }

    func testStandaloneCommandAndOptionPreserveSideAndNeverRepeat() {
        for pair in sides {
            for (code, flags) in [(pair.left, pair.leftFlags), (pair.right, pair.rightFlags)] {
                let key = Action.key(KeyChord(code))
                output.begin(key)
                output.repeatPress(key)
                output.end(key)
                assertKeys([(.flagsChanged, code, flags), (.flagsChanged, code, 0)])
            }
        }
    }

    func testBothSidesKeepGenericFlagUntilLastRelease() {
        for pair in sides {
            let left = Action.key(KeyChord(pair.left))
            let right = Action.key(KeyChord(pair.right))
            output.begin(left)
            output.begin(right)
            output.end(left)
            output.end(right)
            assertKeys([
                (.flagsChanged, pair.left, pair.leftFlags),
                (.flagsChanged, pair.right, pair.leftFlags | pair.rightFlags),
                (.flagsChanged, pair.left, pair.rightFlags),
                (.flagsChanged, pair.right, 0)
            ])
        }
    }

    func testLegacyAndRightSideShortcutFlagsOnDownRepeatAndUp() {
        for pair in sides {
            for (input, code, flags) in [(pair.generic, pair.left, pair.leftFlags),
                                         (pair.rightFlags, pair.right, pair.rightFlags)] {
                let shortcut = Action.key(KeyChord(49, flags: input))
                output.begin(shortcut)
                output.repeatPress(shortcut)
                output.end(shortcut)
                assertKeys([
                    (.flagsChanged, code, flags),
                    (.keyDown, 49, flags), (.keyDown, 49, flags), (.keyUp, 49, flags),
                    (.flagsChanged, code, 0)
                ])
            }
        }
    }

    func testDisconnectReleasesSharedRightModifierOnceAndClearsState() {
        for pair in sides {
            let modifier = Action.key(KeyChord(pair.right))
            let shortcut = Action.key(KeyChord(49, flags: pair.rightFlags))
            let plain = Action.key(KeyChord(49))
            output.begin(modifier)
            output.begin(modifier)
            output.begin(shortcut)
            output.end(modifier)
            output.releaseAll()
            output.end(shortcut)
            output.end(modifier)
            output.begin(plain)
            output.end(plain)
            assertKeys([
                (.flagsChanged, pair.right, pair.rightFlags),
                (.keyDown, 49, pair.rightFlags), (.keyUp, 49, pair.rightFlags),
                (.flagsChanged, pair.right, 0),
                (.keyDown, 49, 0), (.keyUp, 49, 0)
            ])
        }
    }

    func testSharedChordAndModifierLifetimes() {
        let cmd = CGEventFlags.maskCommand.rawValue
        let space = Action.key(KeyChord(49, flags: cmd))
        let tab = Action.key(KeyChord(48, flags: cmd))
        output.begin(space)
        output.begin(space)
        output.end(space)
        output.repeatPress(space)
        output.begin(tab)
        output.end(space)
        output.releaseAll()
        output.end(tab)
        output.repeatPress(tab)

        XCTAssertEqual(events.map(\.type), [.flagsChanged, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp, .flagsChanged])
        XCTAssertEqual(events.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [55, 49, 49, 48, 49, 48, 55])
        XCTAssertEqual(events.map { $0.getIntegerValueField(.keyboardEventAutorepeat) }, [0, 0, 1, 0, 0, 0, 0])
        XCTAssertTrue(events.dropLast().allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertEqual(events.last?.flags, [])
    }

    func testMouseDragAcrossMonitorOriginAndDisconnect() {
        output.begin(.mouse(.left))
        output.move(dx: 501, dy: -25)
        position = CGPoint(x: 1, y: -85)
        output.releaseAll()
        output.move(dx: -2, dy: 2)
        XCTAssertEqual(events.map(\.type), [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved])
        XCTAssertEqual(events.map(\.location), [CGPoint(x: -500, y: -60), position, position, CGPoint(x: -1, y: -83)])
    }

    func testReleaseAllEndsDragOnceWhenCursorBecomesUnavailable() {
        var cursor: CGPoint? = CGPoint(x: 80, y: 90)
        let output = MacOutput(cursor: { cursor }, post: { [unowned self] in events.append($0) })
        output.begin(.mouse(.right))
        output.move(dx: -20, dy: 12)
        cursor = nil
        output.releaseAll()
        output.releaseAll()
        output.end(.mouse(.right))
        XCTAssertEqual(events.map(\.type), [.rightMouseDown, .rightMouseDragged, .rightMouseUp])
        XCTAssertEqual(events.last?.location, CGPoint(x: 60, y: 102))
    }

    func testFailedPressCannotDragOrReleaseAnEarlierClick() {
        var cursor: CGPoint? = .zero
        let output = MacOutput(cursor: { cursor }, post: { [unowned self] in events.append($0) })
        output.begin(.mouse(.left))
        output.end(.mouse(.left))
        cursor = nil
        output.begin(.mouse(.left))
        cursor = .zero
        output.move(dx: 1, dy: 2)
        output.releaseAll()
        XCTAssertEqual(events.map(\.type), [.leftMouseDown, .leftMouseUp, .mouseMoved])
    }

    func testDoubleClickAndClickAfterMoving() {
        for _ in 0..<2 {
            output.begin(.mouse(.left))
            output.end(.mouse(.left))
        }
        position.x += 60
        output.begin(.mouse(.left))
        output.end(.mouse(.left))
        XCTAssertEqual(events.map { $0.getIntegerValueField(.mouseEventClickState) }, [1, 1, 2, 2, 1, 1])
    }

    func testFractionalMovementAndScrollAreIndependent() {
        output.move(dx: 0.5, dy: 0)
        for _ in 0..<4 { output.scroll(dx: -0.25, dy: 0.25) }
        output.move(dx: 0.5, dy: 0)
        XCTAssertEqual(events.map(\.type), [.scrollWheel, .mouseMoved])
        XCTAssertEqual(events.first?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 1)
        XCTAssertEqual(events.first?.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -1)
        XCTAssertEqual(events.last?.getIntegerValueField(.mouseEventDeltaX), 1)
    }

    func testMediaDownRepeatAndRelease() {
        output.begin(.media(.brightnessUp))
        output.repeatPress(.media(.brightnessUp))
        output.end(.media(.brightnessUp))
        let media = events.compactMap { NSEvent(cgEvent: $0) }
        XCTAssertEqual(media.map(\.type), [.systemDefined, .systemDefined, .systemDefined])
        XCTAssertEqual(media.map(\.data1), [0x020A00, 0x020A01, 0x020B00])
    }

    func testUnicodeChunkBoundary() {
        let text = String(repeating: "a", count: 19) + "🦋 écriture 本 🍎"
        output.begin(.text(text))
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp, .keyDown, .keyUp])
        var typed = ""
        for event in events where event.type == .keyDown {
            var count = 0
            var units = [UniChar](repeating: 0, count: 20)
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
            typed += String(decoding: units.prefix(count), as: UTF16.self)
        }
        XCTAssertEqual(typed, text)
    }
}
