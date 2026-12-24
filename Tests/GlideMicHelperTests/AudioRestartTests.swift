import Foundation
import XCTest
@testable import GlideMicHelper

/// Inspect the prepared process only. No service, XPC, HAL or preferences.
final class AudioRestartTests: XCTestCase {
    func testOnlyTheAudioDaemonIsTargetedOnceEvenAcrossConnections() {
        var calls = 0
        var restart = AudioRestart(trustedDriver: { true }, diagnosticsIdle: { true }) { task in
            calls += 1
            XCTAssertEqual(task.executableURL?.path, "/usr/bin/killall")
            XCTAssertEqual(task.arguments, ["-TERM", "-u", "_coreaudiod", "coreaudiod"])
            XCTAssertEqual(task.environment, ["PATH": "/usr/bin:/bin", "LC_ALL": "C"])
            XCTAssertFalse(task.isRunning)
            return true
        }
        XCTAssertTrue(restart.request(captureActive: false) { true })
        XCTAssertFalse(restart.request(captureActive: false) { true })
        XCTAssertEqual(calls, 1)
    }

    func testRefusesActiveCaptureDiagnosticsUntrustedDriverAndLogout() {
        var driver = false
        var idle = false
        var restart = AudioRestart(trustedDriver: { driver }, diagnosticsIdle: { idle }) { _ in
            XCTFail("Unexpected attempt")
            return false
        }
        XCTAssertFalse(restart.request(captureActive: false) { true })
        driver = true
        XCTAssertFalse(restart.request(captureActive: false) { true })
        idle = true
        XCTAssertFalse(restart.request(captureActive: true) { true })
        XCTAssertFalse(restart.request(captureActive: false) { false })
        var checks = 0
        XCTAssertFalse(restart.request(captureActive: false) { checks += 1; return checks == 1 })
        XCTAssertEqual(checks, 2)
        XCTAssertFalse(restart.attempted)
    }

    func testFailureDoesNotStartAnotherAttempt() {
        var calls = 0
        var restart = AudioRestart(trustedDriver: { true }, diagnosticsIdle: { true }) { _ in
            calls += 1
            return false
        }
        XCTAssertFalse(restart.request(captureActive: false) { true })
        XCTAssertFalse(restart.request(captureActive: false) { true })
        XCTAssertEqual(calls, 1)
    }
}
