import AppKit
import GlideCore
import SwiftUI
import XCTest
@testable import Glide

final class ShortcutPresetTests: XCTestCase {
    func testHelpAndEditorUseTheSameEightMacShortcuts() {
        let expected: [(String, UInt16, CGEventFlags, [String])] = [
            ("Mission Control", 126, .maskControl, ["⌃ Control", "↑"]),
            ("App Exposé", 125, .maskControl, ["⌃ Control", "↓"]),
            ("Previous desktop", 123, .maskControl, ["⌃ Control", "←"]),
            ("Next desktop", 124, .maskControl, ["⌃ Control", "→"]),
            ("Show desktop", 103, .maskSecondaryFn, ["fn", "F11"]),
            ("Switch apps", 48, .maskCommand, ["⌘ Command", "Tab"]),
            ("Spotlight", 49, .maskCommand, ["⌘ Command", "Space"]),
            ("Lock screen", 12, [.maskControl, .maskCommand], ["⌃ Control", "⌘ Command", "Q"])
        ]
        XCTAssertEqual(Set(ShortcutPreset.all.map(\.id)).count, expected.count)
        XCTAssertEqual(ShortcutPreset.all.count, expected.count)
        for (preset, reference) in zip(ShortcutPreset.all, expected) {
            XCTAssertEqual(preset.name, reference.0)
            XCTAssertEqual(preset.chord, KeyChord(reference.1, flags: reference.2.rawValue))
            XCTAssertEqual(preset.keycaps, reference.3)
            XCTAssertEqual(ShortcutPreset.matching(preset.chord)?.id, preset.id)
        }
    }

    func testMatchingRecognizesDefaultAndLeftModifiersWithoutMaskingCustomSides() throws {
        let spotlight = KeyChord(49, flags: CGEventFlags.maskCommand.rawValue)
        XCTAssertEqual(Action.key(spotlight), Assignment.standard(.siri).press)
        let left = try XCTUnwrap(ModifierKey.key(55))
        let right = try XCTUnwrap(ModifierKey.key(54))
        let option = try XCTUnwrap(ModifierKey.key(58))
        XCTAssertEqual(ShortcutPreset.matching(spotlight.setting(left, down: true))?.name, "Spotlight")
        XCTAssertNil(ShortcutPreset.matching(spotlight.setting(right, down: true)))
        XCTAssertNil(ShortcutPreset.matching(spotlight.setting(option, down: true)))
        XCTAssertNil(ShortcutPreset.matching(KeyChord(49)))
        XCTAssertNil(ShortcutPreset.matching(KeyChord(103)))
    }

    @MainActor
    func testAssignmentEditorFitsEachCustomShortcutIndependently() {
        _ = NSApplication.shared
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = GlideModel(settingsURL: folder.appending(path: "settings.json"))
        let preset = Action.key(ShortcutPreset.all[0].chord)
        let press = Action.key(KeyChord(36))
        let hold = Action.key(KeyChord(126))

        func height(_ press: Action, _ hold: Action, limit: CGFloat = 566) -> CGFloat {
            model.config.assign(Assignment(press, hold: hold), to: .tv)
            let editor = AssignmentEditor(model: model, input: .tv, app: "", maxHeight: limit) {}
            return NSHostingView(rootView: editor).fittingSize.height
        }

        let collapsed = height(preset, preset)
        let pressOnly = height(press, preset)
        let holdOnly = height(preset, hold)
        let both = height(press, hold)
        XCTAssertGreaterThan(pressOnly, collapsed)
        XCTAssertGreaterThan(holdOnly, collapsed)
        XCTAssertGreaterThan(both, max(pressOnly, holdOnly))
        XCTAssertEqual(height(press, hold, limit: collapsed), collapsed, accuracy: 1)
    }

    @MainActor
    func testManualMenuOffersEveryNamedKeyExactlyOnce() {
        let codes = ShortcutEditor.commonKeys + ShortcutEditor.characterKeys
            + ShortcutEditor.functionKeys + ShortcutEditor.keypadKeys
        XCTAssertEqual(Set(codes), Set(KeyChord.keys.keys))
        XCTAssertEqual(codes.count, KeyChord.keys.count)
        XCTAssertTrue(ShortcutEditor.keypadKeys.allSatisfy { !ShortcutEditor.functionKeys.contains($0) })
    }

    func testPresetsRoundTripAsNormalPressHoldAndSwipeMappings() throws {
        var config = Configuration()
        config.enableDictation(for: .a2540)
        config.setMicrophoneEnabled(true, for: .a3592)
        for preset in ShortcutPreset.all {
            let action = Action.key(preset.chord)
            config.assign(Assignment(action, hold: .media(.next)), to: .tv)
            config.assign(Assignment(.mouse(.left), hold: action), to: .siri, app: "example")
            config.assign(Assignment(action), to: .swipeRight)
            let saved = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(saved, config)
            XCTAssertEqual(saved.assignment(.tv).press, action)
            XCTAssertEqual(saved.assignment(.siri, app: "example").hold, action)
            XCTAssertEqual(saved.assignment(.swipeRight).press, action)
            XCTAssertTrue(saved.dictates(for: .a2540))
            XCTAssertTrue(saved.microphoneEnabled(for: .a3592))
        }
    }
}
