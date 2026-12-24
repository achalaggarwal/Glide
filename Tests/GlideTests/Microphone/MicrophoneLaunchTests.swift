import XCTest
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
    }
}
