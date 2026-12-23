import Foundation
import XCTest
import GlideCore

final class RemoteReportTests: XCTestCase {
    private enum Edge: Equatable {
        case down(Control), up(Control)
    }

    private var report = RemoteReport()

    private func receive(_ bytes: [UInt8], id: UInt32 = 0xFA) -> [Edge] {
        var events: [Edge] = []
        bytes.withUnsafeBufferPointer { buffer in
            report.accept(buffer, id: id) { control, down in
                events.append(down ? .down(control) : .up(control))
            }
        }
        return events
    }

    func testFirstGenerationButtonBitsWithAndWithoutReportPrefix() {
        let inputs: [(UInt8, Control)] = [
            (0x01, .tv), (0x02, .volumeUp), (0x04, .volumeDown), (0x08, .playPause),
            (0x10, .siri), (0x20, .menu), (0x80, .click)
        ]
        for (bit, control) in inputs {
            XCTAssertEqual(receive([0xFA, bit]), [.down(control)])
            XCTAssertEqual(receive([0]), [.up(control)])
            XCTAssertEqual(receive([bit]), [.down(control)])
            XCTAssertEqual(receive([0xFA, 0], id: 0), [.up(control)])
        }
        XCTAssertEqual(receive([0x40]), [])
        XCTAssertEqual(receive([0]), [])
    }

    func testChordEmitsOnlyChangedEdgesAcrossDuplicateReports() {
        XCTAssertEqual(receive([0xFA, 0x22], id: 0), [.down(.volumeUp), .down(.menu)])
        XCTAssertEqual(receive([0x22]), [])
        XCTAssertEqual(receive([0x62]), []) // Reserved bit changed.
        XCTAssertEqual(receive([0xA0]), [.up(.volumeUp), .down(.click)])
        XCTAssertEqual(receive([0xFA, 0xA0]), [])
        XCTAssertEqual(receive([0]), [.up(.menu), .up(.click)])
        XCTAssertEqual(receive([0]), [])
    }

    func testMalformedAndUnrelatedReportsLeavePreviousStateUntouched() {
        XCTAssertEqual(receive([0x80]), [.down(.click)])
        XCTAssertEqual(receive([]), [])
        XCTAssertEqual(receive([0], id: 0), [])
        XCTAssertEqual(receive([0], id: 0xFB), [])
        XCTAssertEqual(receive([0xFB, 0]), [])
        XCTAssertEqual(receive([0xFA, 0], id: 0xFC), [])
        XCTAssertEqual(receive([0xFA, 0, 0]), [])
        XCTAssertEqual(receive([0x80]), [])
        XCTAssertEqual(receive([0]), [.up(.click)])
    }
}

final class ButtonTests: XCTestCase {
    private var engine = ButtonEngine()
    private let key = Action.key(KeyChord(35, flags: (1 << 20) | (1 << 17)))
    private let alternate = Action.shortcut("Start recording")

    func testImmediatePressKeepsOriginalChordThroughAppChangeAndDuplicateDown() {
        var config = Configuration()
        config.assign(Assignment(key), to: .siri, app: "editor")
        XCTAssertEqual(engine.down(.siri, config.assignment(.siri, app: "editor"), at: 0), [.begin(key)])
        XCTAssertNil(engine.nextDeadline)
        XCTAssertEqual(engine.down(.siri, config.assignment(.siri), at: 0.1), [])
        XCTAssertEqual(engine.up(.siri, at: 0.2), [.end(key)])
        XCTAssertEqual(engine.up(.siri, at: 0.3), [])
    }

    func testDeferredTapAndHoldEitherSideOfDeadline() {
        let binding = Assignment(key, hold: alternate)
        XCTAssertEqual(engine.down(.tv, binding, at: 0), [])
        XCTAssertEqual(engine.nextDeadline, 0.4)
        XCTAssertEqual(engine.advance(to: 0.399), [])
        XCTAssertEqual(engine.up(.tv, at: 0.399), [.begin(key), .end(key)])
        XCTAssertEqual(engine.advance(to: 0.4), [])

        XCTAssertEqual(engine.down(.tv, binding, at: 1, holdSeconds: 0.5), [])
        XCTAssertEqual(engine.advance(to: 1.5), [.begin(alternate)])
        XCTAssertNil(engine.nextDeadline)
        XCTAssertEqual(engine.advance(to: 2), [])
        XCTAssertEqual(engine.up(.tv, at: 2), [.end(alternate)])
    }

    func testReleaseCanBeatTheHoldTimer() {
        for releaseTime in [0.4, 0.9] {
            XCTAssertEqual(engine.down(.menu, Assignment(key, hold: alternate), at: 0), [])
            XCTAssertEqual(engine.up(.menu, at: releaseTime), [.begin(alternate), .end(alternate)])
            XCTAssertEqual(engine.advance(to: 1), [])
        }
    }

    func testHoldOnlyAndClampedTiming() {
        let holdOnly = Assignment(.none, hold: alternate)
        XCTAssertEqual(engine.down(.tv, holdOnly, at: 0, holdSeconds: -1), [])
        XCTAssertEqual(engine.nextDeadline, 0.18)
        XCTAssertEqual(engine.up(.tv, at: 0.1), [])
        XCTAssertEqual(engine.down(.tv, holdOnly, at: 1, holdSeconds: 10), [])
        XCTAssertEqual(engine.nextDeadline, 2.5)
        XCTAssertEqual(engine.up(.tv, at: 3), [.begin(alternate), .end(alternate)])
    }

    func testRepeatsWaitThenRescheduleWithoutBurstingAfterDelayedTimer() throws {
        let volume = Action.media(.volumeUp)
        XCTAssertEqual(engine.down(.volumeUp, .standard(.volumeUp), at: 0), [.begin(volume)])
        XCTAssertEqual(engine.advance(to: 0.349), [])
        XCTAssertEqual(engine.advance(to: 0.35), [.repeatPress(volume)])
        XCTAssertEqual(try XCTUnwrap(engine.nextDeadline), 0.425, accuracy: 1e-9)
        XCTAssertEqual(engine.advance(to: 1), [.repeatPress(volume)])
        XCTAssertEqual(engine.advance(to: 1), [])
        XCTAssertEqual(engine.up(.volumeUp, at: 1.01), [.end(volume)])
        XCTAssertNil(engine.nextDeadline)
        XCTAssertEqual(engine.advance(to: 2), [])
    }

    func testNonrepeatableActionsNeverStartRepeatTimers() {
        let actions: [Action] = [.mouse(.left), .media(.mute), .toggleMode, .shell("pwd"), alternate]
        for action in actions {
            XCTAssertEqual(engine.down(.click, Assignment(action, repeats: true), at: 0), [.begin(action)])
            XCTAssertNil(engine.nextDeadline)
            XCTAssertEqual(engine.advance(to: 1), [])
            XCTAssertEqual(engine.up(.click, at: 1), [.end(action)])
        }
    }

    func testCancelReleasesActiveButtonsOnceAndDiscardsPendingTaps() {
        XCTAssertEqual(engine.down(.click, .standard(.click), at: 0), [.begin(.mouse(.left))])
        XCTAssertEqual(engine.down(.tv, Assignment(key, hold: alternate), at: 0), [])
        XCTAssertEqual(engine.down(.menu, Assignment(key, repeats: true), at: 0), [.begin(key)])
        XCTAssertEqual(engine.nextDeadline, 0.35)
        let effects = engine.cancel()
        XCTAssertEqual(effects.count, 2)
        XCTAssertTrue(effects.contains(.end(key)))
        XCTAssertTrue(effects.contains(.end(.mouse(.left))))
        XCTAssertNil(engine.nextDeadline)
        XCTAssertEqual(engine.advance(to: 1), [])
        XCTAssertEqual(engine.up(.tv, at: 1), [])
        XCTAssertEqual(engine.cancel(), [])
        XCTAssertEqual(engine.down(.menu, Assignment(key), at: 2), [.begin(key)])
    }
}

final class ConfigurationTests: XCTestCase {
    func testAppOverrideCanDisableOrInheritGlobalMapping() {
        var config = Configuration()
        let app = "com.example.player"
        let global = Assignment(.key(KeyChord(49)))
        config.addApp(id: app, name: "Player")
        config.assign(global, to: .playPause)
        XCTAssertEqual(config.assignment(.playPause, app: app), global)
        XCTAssertFalse(config.customized(.playPause, app: app))

        config.assign(Assignment(.none), to: .playPause, app: app)
        XCTAssertTrue(config.customized(.playPause, app: app))
        XCTAssertEqual(config.assignment(.playPause, app: app), Assignment(.none))
        XCTAssertEqual(config.assignment(.playPause, app: "other"), global)
        config.assign(nil, to: .playPause, app: app)
        XCTAssertEqual(config.assignment(.playPause, app: app), global)
        config.assign(nil, to: .playPause)
        XCTAssertEqual(config.assignment(.playPause, app: app), .standard(.playPause))
    }

    func testRemovingAppClearsItsMappingsAndPreservesGlobals() {
        var config = Configuration()
        let global = Assignment(.toggleMode)
        config.assign(global, to: .menu)
        config.addApp(id: "editor", name: "Editor")
        config.assign(Assignment(.text("Insert")), to: .menu, app: "editor")
        config.removeApp("editor")
        config.addApp(id: "", name: "Invalid")
        config.removeApp("")
        XCTAssertTrue(config.apps.isEmpty)
        XCTAssertFalse(config.customized(.menu, app: "editor"))
        XCTAssertEqual(config.assignment(.menu, app: "editor"), global)
    }

    func testJSONRoundTripPreservesActionsModifiersPadAndProfiles() throws {
        var config = Configuration()
        config.holdSeconds = 0.55
        config.pad.mode = .swipes
        config.pad.tracking = 1.75
        config.pad.scrolling = 0.8
        config.pad.edgeScroll = false
        config.pad.natural = false
        config.pad.tapToClick = true
        config.assign(Assignment(.key(KeyChord(8, flags: 0x120000)), hold: .toggleMode), to: .tv)
        config.assign(Assignment(.media(.brightnessDown), repeats: true), to: .volumeDown)
        config.assign(Assignment(.open("/Applications/Music.app")), to: .swipeRight)
        config.addApp(id: "editor", name: "Editor")
        config.assign(Assignment(.text("Hello 👋\n"), hold: .shortcut("Read selection")), to: .tv, app: "editor")
        config.assign(Assignment(.mouse(.middle), hold: .shell("pwd")), to: .click, app: "editor")
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: data), config)
    }
}
