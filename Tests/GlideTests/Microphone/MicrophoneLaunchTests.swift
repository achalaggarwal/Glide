import XCTest
import GlideCore
@testable import Glide

final class MicrophoneLaunchTests: XCTestCase {
    func testFirstLaunchOffersSetupOnceAndOrdinaryReopensShowControls() throws {
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: true).section, .microphone)
        XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: true).section, .buttons)
        XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: false).section, .buttons)
    }

    func testReturnFromInstallerResumesOnceEvenIfCancelled() throws {
        for bundled in [true, false] {
            let name = UUID().uuidString
            let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { prefs.removePersistentDomain(forName: name) }
            MicrophoneLaunch.installerOpened(defaults: prefs)
            XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: bundled), .resume)
            XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: bundled), .controls)
        }
    }

    func testRemovalOnlyClearsMicChoicesAfterComponentsAreGone() throws {
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        var config = Configuration()
        for model in RemoteModel.allCases {
            config.setMicrophoneEnabled(true, for: model)
        }
        XCTAssertEqual(config.enabledMicrophoneModels, RemoteModel.allCases)
        config.assign(Assignment(.key(KeyChord(61))), to: .siri, app: "notes")
        let original = config
        MicrophoneLaunch.installerOpened(action: .uninstall, defaults: prefs)
        let pending = MicrophoneLaunch.consume(defaults: prefs, bundled: false)
        XCTAssertEqual(pending, .removal)
        XCTAssertEqual(pending.section, .microphone)
        pending.reconcile(&config, componentsPresent: true)
        XCTAssertEqual(config, original)
        MicrophoneLaunch.resume.reconcile(&config, componentsPresent: false)
        XCTAssertEqual(config, original)
        pending.reconcile(&config, componentsPresent: false)
        XCTAssertTrue(config.enabledMicrophoneModels.isEmpty)
        XCTAssertEqual(config.mappings, original.mappings)
        XCTAssertEqual(MicrophoneLaunch.consume(defaults: prefs, bundled: true), .controls)
    }

    @MainActor
    func testRestartAvailableOnlyForAnIdleMissingInput() async {
        for step in [MicrophoneSetupStep.getTools, .install, .repair, .waitForInput, .ready] {
            for flags in 0..<8 {
                let allowed = AudioRestart.allowed(step: step, busy: flags & 1 != 0,
                                                   testing: flags & 2 != 0, active: flags & 4 != 0)
                XCTAssertEqual(allowed, step == .waitForInput && flags == 0)
            }
        }
    }

    @MainActor
    func testDiscoveryEventuallySucceedsOrStopsWithoutRestartingAgain() async {
        var waits = 0
        let ready = await AudioRestart.waitForInput(available: { waits == 4 }, delay: { waits += 1 })
        XCTAssertTrue(ready)
        XCTAssertEqual(waits, 4)
        waits = 0
        let timedOut = await AudioRestart.waitForInput(available: { false }, delay: { waits += 1 })
        XCTAssertFalse(timedOut)
        XCTAssertEqual(waits, 24)
        let cancelled = await AudioRestart.waitForInput(available: { false }, delay: { throw CancellationError() })
        XCTAssertFalse(cancelled)
        var active = true
        var probes = 0
        let suspended = await AudioRestart.waitForInput(available: { probes += 1; return false },
                                                       active: { active }, delay: { active = false })
        XCTAssertFalse(suspended)
        XCTAssertEqual(probes, 1)
    }
}
