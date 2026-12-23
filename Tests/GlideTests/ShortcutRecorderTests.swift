import AppKit
import XCTest
import GlideCore
@testable import Glide

final class ShortcutRecorderTests: XCTestCase {
    func testStandaloneModifierRecordedOnReleaseAndSavedByPhysicalCode() throws {
        let keys: [(UInt16, UInt64, String)] = [
            (55, 0x100008, "Left Command"), (54, 0x100010, "Right Command"),
            (58, 0x080020, "Left Option"), (61, 0x080040, "Right Option")
        ]
        for (code, raw, name) in keys {
            var recorder = ShortcutRecorder()
            XCTAssertNil(recorder.receive(code: code, flags: .init(rawValue: raw), type: .flagsChanged))
            let chord = try XCTUnwrap(recorder.receive(code: code, flags: [], type: .flagsChanged))
            XCTAssertEqual(chord, KeyChord(code))
            XCTAssertEqual(chord.label, name)
            XCTAssertFalse(Action.key(chord).canRepeat)
            let data = try JSONEncoder().encode(chord)
            XCTAssertEqual(try JSONDecoder().decode(KeyChord.self, from: data).resolvedFlags.rawValue, raw)
        }
    }

    func testRecordCombinationWhenOnlyGenericFlagsAreAvailable() throws {
        var recorder = ShortcutRecorder()
        XCTAssertNil(recorder.receive(code: 54, flags: .maskCommand, type: .flagsChanged))
        XCTAssertNil(recorder.receive(code: 58, flags: [.maskCommand, .maskAlternate], type: .flagsChanged))
        let result = try XCTUnwrap(recorder.receive(code: 40, flags: [.maskCommand, .maskAlternate], type: .keyDown))
        XCTAssertEqual(result, KeyChord(40, flags: 0x180030))
        XCTAssertEqual(result.label, "L⌥R⌘K")
    }

    func testRecorderKeepsDeviceBitsAndIgnoresUnrelatedFlags() {
        var recorder = ShortcutRecorder()
        let flags = CGEventFlags(rawValue: 0x080040).union([.maskAlphaShift, .maskSecondaryFn, .maskNumericPad])
        let result = recorder.receive(code: 126, flags: flags, type: .keyDown)
        XCTAssertEqual(result, KeyChord(126, flags: 0x080040))
    }

    func testSwitchingSideReplacesPreviousSideAndPreservesOtherModifiers() throws {
        let initial = KeyChord(49, flags: 0x100000)
        let right = try XCTUnwrap(ModifierKey.key(54))
        let left = try XCTUnwrap(ModifierKey.key(55))
        let option = try XCTUnwrap(ModifierKey.key(61))
        XCTAssertEqual(initial.label, "⌘Space")
        let both = initial.setting(right, down: true).setting(option, down: true)
        XCTAssertEqual(both.flags, 0x180050)
        XCTAssertEqual(both.setting(left, down: true).flags, 0x180048)
        XCTAssertEqual(both.setting(right, down: false).flags, 0x080040)
        XCTAssertEqual(both.setting(option, down: false).setting(right, down: false).flags, 0)
    }
}
